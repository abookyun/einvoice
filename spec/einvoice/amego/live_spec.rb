# frozen_string_literal: true

# Drives Amego's real API with its published shared test account. Skipped
# unless AMEGO_LIVE=1, so CI and a normal `rspec` run stay offline. The fake in
# the provider spec covers the same ground deterministically.
#
#   AMEGO_LIVE=1 bundle exec rspec spec/einvoice/amego/live_spec.rb
#
# Override with AMEGO_BAN / AMEGO_APP_KEY to run it against your own test
# account. Amego has one host for test and production, so never point it at a
# production account.
#
# What it is for: the fake can only prove that the adapter agrees with our
# reading of the docs. This checks the reading itself: the sign, the form
# encoding, the totals, the response shapes and the codes the error mapping
# uses. docs/providers/amego/api.md lists the open questions it answers.
RSpec.describe "Amego live API", :live do
  before(:all) do
    skip "set AMEGO_LIVE=1 to run the live Amego specs" unless ENV["AMEGO_LIVE"] == "1"
  end

  let(:provider) do
    ban = ENV.fetch("AMEGO_BAN", Einvoice::Amego::SANDBOX[:ban])
    app_key = ENV.fetch("AMEGO_APP_KEY", Einvoice::Amego::SANDBOX[:app_key])
    # This spec picks mode from the BAN, so that AMEGO_BAN can point it at
    # another account. An app must not: its mode comes from where it runs, or
    # the check always passes.
    mode = Einvoice::Amego.sandbox?(ban: ban) ? Einvoice::ProviderMode::TEST : Einvoice::ProviderMode::PRODUCTION
    Einvoice::Amego::Provider.new(ban: ban, app_key: app_key, mode: mode)
  end

  # The test account is shared with every other developer, so ids must not
  # collide. Allowance numbers are max 16: 2 + 12 + 2.
  def unique_id(prefix)
    "#{prefix}#{Time.now.strftime('%y%m%d%H%M%S')}#{rand(10..99)}"
  end

  def issue_input(order, overrides = {})
    {
      order_id: order,
      buyer: { email: "test@example.com" },
      items: [{ description: "整合 測試 商品", quantity: 2, unit_price: 50, amount: 100 }],
      amount: { sales_amount: 100, tax_amount: 0, total_amount: 100 },
      tax_type: "TAXABLE",
      price_mode: "TAX_INCLUSIVE"
    }.merge(overrides)
  end

  # A change waits in Amego's queue (3050121, 3050131, 4050141), which the
  # adapter reports as RETRY_LATER. Retry a few times.
  def retry_queued(attempts: 6, wait: 5)
    yield
  rescue Einvoice::ConflictError => e
    raise unless e.reason == Einvoice::Reason::RETRY_LATER && (attempts -= 1).positive?

    sleep wait
    retry
  end

  it "issues a B2C invoice and reads it back by order id and by number" do
    order = unique_id("RB")
    issued = provider.issue(issue_input(order))

    expect(issued.invoice_number).to match(/\A[A-Z]{2}\d{8}\z/)
    expect(issued.random_code).to match(/\A\d{4}\z/)
    expect(issued.invoice_datetime).to be_within(300).of(Time.now)
    expect(issued.reference.buyer_name).to eq("消費者")

    found = provider.query({ invoice: { order_id: order } })
    expect(found.invoice_number).to eq(issued.invoice_number)
    expect(found.order_id).to eq(order)
    expect(found.amount).to eq(Einvoice::AmountSummary.new(sales_amount: 100, tax_amount: 0, total_amount: 100))
    # The space survives the form encoding, and the sign was accepted with it.
    expect(found.items.first.description).to eq("整合 測試 商品")
    expect(found.status).to eq(Einvoice::InvoiceStatus::ISSUED)
    expect(found.reference).to have_attributes(tax_type: Einvoice::TaxType::TAXABLE, tax_rate: Rational(5, 100))

    expect(provider.query({ invoice: issued.reference }).invoice_number).to eq(issued.invoice_number)
  end

  # Amego takes TaxRate 0 for an invoice with no taxed item (docs, section 4.2).
  it "issues a tax-free invoice with a rate of 0" do
    order = unique_id("RB")
    provider.issue(issue_input(order, tax_type: "TAX_FREE"))

    found = provider.query({ invoice: { order_id: order } })
    expect(found.reference).to have_attributes(tax_type: Einvoice::TaxType::TAX_FREE, tax_rate: 0)
  end

  it "issues a B2B invoice with the tax split out" do
    order = unique_id("RB")
    issued = provider.issue(issue_input(order, buyer: { ubn: "28080623", name: "光貿科技" },
                                               items: [{ description: "整合測試商品", quantity: 1, unit_price: 1050,
                                                         amount: 1050 }],
                                               amount: { sales_amount: 1000, tax_amount: 50, total_amount: 1050 }))
    expect(issued.reference).to have_attributes(buyer_ubn: "28080623", buyer_name: "光貿科技")

    found = provider.query({ invoice: { order_id: order } })
    expect(found.amount).to eq(Einvoice::AmountSummary.new(sales_amount: 1000, tax_amount: 50, total_amount: 1050))
    expect(found.buyer.ubn).to eq("28080623")
    expect(found.reference.buyer_name).to eq("光貿科技")
  end

  it "credits a B2C invoice, splitting the tax, then cancels the allowance" do
    issued = provider.issue(issue_input(unique_id("RB"), items: [
                                          { description: "整合測試商品", quantity: 1, unit_price: 99, amount: 99 }
                                        ], amount: { sales_amount: 99, tax_amount: 0, total_amount: 99 }))
    number = unique_id("AL")

    allowance = retry_queued do
      provider.allowance({ invoice: issued.reference, allowance_id: number,
                           items: [{ description: "整合測試商品", quantity: 1, unit_price: 99, amount: 99 }],
                           amount: { sales_amount: 94, tax_amount: 5, total_amount: 99 },
                           price_mode: "TAX_INCLUSIVE" })
    end
    expect(allowance.allowance_number).to eq(number)

    cancelled = retry_queued do
      provider.void_allowance({ allowance: allowance.reference })
    end
    expect(cancelled.allowance_number).to eq(number)
  end

  # 94 over 3 is 31.3333333 after rounding, so UnitPrice × Quantity misses
  # Amount by 0.0000001 (docs, section 4.3).
  it "credits a line whose unit price does not divide evenly" do
    item = { description: "整合測試商品", quantity: 3, unit_price: 33, amount: 99 }
    issued = provider.issue(issue_input(unique_id("RB"), items: [item],
                                                       amount: { sales_amount: 99, tax_amount: 0, total_amount: 99 }))
    number = unique_id("AL")

    allowance = retry_queued do
      provider.allowance({ invoice: issued.reference, allowance_id: number, items: [item],
                           amount: { sales_amount: 94, tax_amount: 5, total_amount: 99 },
                           price_mode: "TAX_INCLUSIVE" })
    end
    expect(allowance.allowance_number).to eq(number)

    retry_queued { provider.void_allowance({ allowance: allowance.reference }) }
  end

  it "voids an invoice, and refuses a second void" do
    issued = provider.issue(issue_input(unique_id("RB")))
    voided = retry_queued { provider.void({ invoice: issued.reference, reason: "整合測試作廢" }) }
    expect(voided.status).to eq(Einvoice::InvoiceStatus::VOIDED)

    expect { provider.void({ invoice: issued.reference, reason: "整合測試作廢" }) }
      .to raise_error(Einvoice::ConflictError)
  end

  # 9000113 means "not registered" (docs, section 6.4).
  it "checks a mobile barcode" do
    expect(provider.validate_carrier({ type: "MOBILE_BARCODE", code: "/ZZZZZZZ" })).to be(false)
    expect { provider.raw("/json/barcode", { barCode: "/ZZZZZZZ" }) }
      .to raise_error(Einvoice::NotFoundError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::CARRIER_NOT_REGISTERED)
        expect(error.raw_code).to eq("9000113")
      }
  end

  it "maps g0401 field errors to ValidationError" do
    expect { provider.raw("/json/g0401", [{ "AllowanceNumber" => "" }]) }
      .to raise_error(Einvoice::ValidationError) { |error|
        expect(error.raw_code).to eq("4040121")
      }
  end

  it "reaches no-data endpoints through #raw" do
    result = provider.raw("/json/lottery_type")
    expect(result["code"]).to eq(0)
    expect(result["data"]).to be_an(Array).and be_any
    expect(result["data"].first).to include("type", "name")
  end

  it "fetches server_time, remaining_numbers, and track_all" do
    server_time = provider.server_time
    expect(server_time).to be_a(Time)
    expect(server_time.utc_offset).to eq(8 * 3600)
    expect(server_time).to be_within(300).of(Time.now)

    expect(provider.remaining_numbers).to be_an(Integer).and be >= 0

    today = Einvoice::Taipei.date(Time.now)
    tracks = provider.raw("/json/track_all", { "Year" => today.year, "Period" => (today.month - 1) / 2 })
    expect(tracks["code"]).to eq(0)
    expect(tracks["data"]).to be_an(Array).and be_any
    layer1 = tracks["data"].first
    expect(layer1["layer"]).to eq(1)
    layer2 = layer1["data"].first
    expect(layer2["layer"]).to eq(2)
    expect(layer2["data"].first["layer"]).to eq(3)
  end

  it "checks credentials without using an invoice number" do
    status = provider.raw("/json/invoice_status", [{ "InvoiceNumber" => "AA00000000" }])
    expect(status["data"].first["type"]).to eq("NOT_FOUND")

    wrong = Einvoice::Amego::Provider.new(ban: Einvoice::Amego::SANDBOX[:ban], app_key: "wrong-key")
    expect { wrong.raw("/json/invoice_status", [{ "InvoiceNumber" => "AA00000000" }]) }
      .to raise_error(Einvoice::AuthError) { |error| expect(error.raw_code).to eq("16") }
  end

  it "maps unknown invoices and allowances to NotFoundError" do
    expect { provider.query({ invoice: "ZZ00000000" }) }.to raise_error(Einvoice::NotFoundError)
    expect { provider.void({ invoice: "ZZ00000000", reason: "整合測試" }) }
      .to raise_error(Einvoice::NotFoundError)
    expect { provider.void_allowance({ allowance: "NOPE0000000000" }) }
      .to raise_error(Einvoice::NotFoundError)
  end
end
