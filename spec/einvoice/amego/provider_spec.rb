# frozen_string_literal: true

RSpec.describe Einvoice::Amego::Provider do
  subject(:provider) { described_class.new(**FakeAmego::CREDENTIALS) }

  let!(:amego) { FakeAmego.new.install! }

  # The contract calls allowance with issued.reference (which now carries
  # buyer_name), so the allowance skips invoice_query.
  # An order id of 41 characters: Amego's limit, not the MIG's.
  it_behaves_like "an invoice provider", unknown_reference: { number: "ZZ00000000" },
                                         unsupported_issue: { order_id: "O" * 41 }
end

RSpec.describe Einvoice::Amego::Provider, "adapter details" do
  subject(:provider) { described_class.new(**FakeAmego::CREDENTIALS) }

  let!(:amego) { FakeAmego.new.install! }

  let(:issue_input) do
    { order_id: "ORDER_1", buyer: { name: "王小明", email: "b@x.com", phone: "0912345678" },
      items: [{ description: "商品一", quantity: 2, unit_price: 50, amount: 100, unit: "個", remark: "備註" }],
      amount: { sales_amount: 100, tax_amount: 0, total_amount: 100 },
      tax_type: "TAXABLE", price_mode: "TAX_INCLUSIVE", carrier: { type: "MOBILE_BARCODE", code: "/ABC1234" } }
  end

  def credit(issued, **extra)
    provider.allowance({ invoice: issued&.reference, allowance_id: "AL_X",
                         items: [{ description: "商品一", quantity: 1, unit_price: 100, amount: 100 }],
                         amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 },
                         price_mode: "TAX_INCLUSIVE", **extra })
  end

  it "identifies itself and declares what it can do" do
    expect(provider.name).to eq("amego")
    expect(provider).to be_supports(Einvoice::Capability::B2B)
    expect(provider).to be_supports(Einvoice::Capability::MIXED_TAX)
    expect(provider).to be_supports(Einvoice::Capability::QUERY_BY_ORDER_ID)
    expect(provider).to be_supports(Einvoice::Capability::CARRIER_VALIDATION)
    expect(provider).not_to be_supports(Einvoice::Capability::FOREIGN_CURRENCY)
    expect(provider).not_to be_supports(Einvoice::Capability::SCHEDULED_ISSUE)
  end

  it "uses the published test account by default host" do
    expect(described_class.new(**Einvoice::Amego::SANDBOX).client.base_url).to eq("https://invoice-api.amego.tw")
  end

  describe "#issue" do
    it "reads the number, the time and the random code, and returns a reference" do
      result = provider.issue(issue_input)

      expect(amego.path).to eq("/json/f0401")
      expect(result.invoice_number).to match(/\AAB\d{8}\z/)
      expect(result.random_code).to match(/\A\d{4}\z/)
      expect(result.invoice_datetime.utc_offset).to eq(8 * 3600)
      expect(result.raw["code"]).to eq(0)
      expect(result.reference).to have_attributes(number: result.invoice_number, order_id: "ORDER_1",
                                                  buyer_ubn: nil, buyer_name: "王小明",
                                                  tax_type: Einvoice::TaxType::TAXABLE,
                                                  tax_rate: Rational(5, 100))
    end

    it "records the fallback BuyerName in IssueInvoiceResult#reference when buyer name is omitted" do
      b2c = provider.issue(issue_input.merge(order_id: "ORDER_B2C", buyer: { email: "b@x.com" }))
      expect(b2c.reference.buyer_name).to eq("消費者")

      b2b = provider.issue(issue_input.merge(order_id: "ORDER_B2B", buyer: { ubn: "53538851" },
                                             amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }))
      expect(b2b.reference).to have_attributes(buyer_ubn: "53538851", buyer_name: "53538851")
    end

    it "maps a duplicate order id to a ConflictError" do
      provider.issue(issue_input)
      expect { provider.issue(issue_input) }.to raise_error(Einvoice::ConflictError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::DUPLICATE_ORDER)
      }
    end
  end

  describe "#query" do
    it "maps the invoice back to the unified model" do
      issued = provider.issue(issue_input)
      found = provider.query({ invoice: { order_id: "ORDER_1" } })

      expect(amego.data).to eq("type" => "order", "order_id" => "ORDER_1")
      expect(found).to have_attributes(invoice_number: issued.invoice_number, random_code: issued.random_code,
                                       order_id: "ORDER_1", status: Einvoice::InvoiceStatus::ISSUED,
                                       tax_type: Einvoice::TaxType::TAXABLE, tax_rate: Rational(5, 100))
      expect(found.invoice_datetime.utc_offset).to eq(8 * 3600)
      expect(found.amount).to eq(Einvoice::AmountSummary.new(sales_amount: 100, tax_amount: 0, total_amount: 100))
      expect(found.buyer).to have_attributes(name: "王小明", ubn: nil, email: "b@x.com", phone: "0912345678")
      expect(found.items.first).to have_attributes(description: "商品一", quantity: 2, unit_price: 50, amount: 100,
                                                   unit: "個", remark: "備註",
                                                   tax_type: Einvoice::TaxType::TAXABLE)
    end

    it "reports ALLOWANCE while an allowance is live, and VOIDED after a void" do
      issued = provider.issue(issue_input)
      allowance = credit(issued)
      expect(provider.query({ invoice: issued.reference }).status).to eq(Einvoice::InvoiceStatus::ALLOWANCE)

      provider.void_allowance({ allowance: allowance.reference })
      expect(provider.query({ invoice: issued.reference }).status).to eq(Einvoice::InvoiceStatus::ISSUED)

      provider.void({ invoice: issued.reference, reason: "取消" })
      expect(provider.query({ invoice: issued.reference }).status).to eq(Einvoice::InvoiceStatus::VOIDED)
    end

    it "gives no status to a cancelled (註銷) invoice" do
      issued = provider.issue(issue_input)
      amego.invoice(issued.invoice_number)["type"] = "C0701"
      expect(provider.query({ invoice: issued.reference }).status).to be_nil
    end

    # invoice_query sends both totals [live]. A bad one used to read as 0.
    it "raises ProviderError for a total that is missing or not a whole number" do
      issued = provider.issue(issue_input)
      [["total_amount", "abc"], ["total_amount", 99.6], ["tax_amount", nil]].each do |field, bad|
        amego.invoice(issued.invoice_number)["report"] = { field => bad }
        expect { provider.query({ invoice: issued.reference }) }
          .to raise_error(Einvoice::ProviderError, /amego response has (no|a) #{field}/)
      end
    end

    it "raises ProviderError for an item number that is not a number, and reads a missing one as nil" do
      issued = provider.issue(issue_input)
      item = { "description" => "a", "quantity" => 1, "unit_price" => "x", "amount" => 100, "tax_type" => 1 }
      amego.invoice(issued.invoice_number)["report"] = { "product_item" => [item] }
      expect { provider.query({ invoice: issued.reference }) }
        .to raise_error(Einvoice::ProviderError, /product_item unit_price that is not a number/)

      amego.invoice(issued.invoice_number)["report"] = { "product_item" => [item.merge("unit_price" => nil)] }
      expect(provider.query({ invoice: issued.reference }).items.first)
        .to have_attributes(quantity: 1, unit_price: nil, amount: 100)
    end

    describe "the tax type of a queried invoice" do
      def query_with(tax_type, *item_types)
        issued = provider.issue(issue_input)
        items = item_types.map do |type|
          { "description" => "a", "quantity" => 1, "unit_price" => 50, "amount" => 50, "tax_type" => type }
        end
        amego.invoice(issued.invoice_number)["report"] = { "tax_type" => tax_type, "product_item" => items }
        provider.query({ invoice: issued.reference })
      end

      it "takes the type from tax_type and gives it to the items without one" do
        found = query_with(1, 1, nil)
        expect(found.tax_type).to eq(Einvoice::TaxType::TAXABLE)
        expect(found.items.map(&:tax_type)).to eq(%i[taxable taxable])
      end

      it "reads 9 as MIXED and keeps the type of each item" do
        found = query_with(9, 1, nil)
        expect(found.tax_type).to eq(Einvoice::TaxType::MIXED)
        expect(found.items.map(&:tax_type)).to eq([:taxable, nil])
      end

      it "leaves the type unknown when tax_type is not known" do
        expect(query_with(7, 1).tax_type).to be_nil
      end
    end

    it "reads a rate that is not a MIG rate as nil" do
      issued = provider.issue(issue_input)
      amego.invoice(issued.invoice_number)["data"]["TaxRate"] = "0.07"
      expect(provider.query({ invoice: issued.reference }).tax_rate).to be_nil
    end

    it "keeps a decimal quantity" do
      provider.issue(issue_input.merge(items: [{ description: "a", quantity: 1.5, unit_price: 100, amount: 150 }],
                                       amount: { sales_amount: 150, tax_amount: 0, total_amount: 150 }))
      expect(provider.query({ invoice: { order_id: "ORDER_1" } }).items.first.quantity).to eq(1.5)
    end

    it "raises ProviderError when the answer has no data" do
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_query")
        .to_return(body: JSON.generate("code" => 0, "msg" => ""))
      expect { provider.query({ invoice: "AB12345678" }) }.to raise_error(Einvoice::ProviderError, /no invoice/)
    end
  end

  describe "#allowance" do
    it "takes buyer_name and date from the reference without calling invoice_query" do
      issued = provider.issue(issue_input)
      result = credit(issued)

      expect(amego.requests.map { |r| r[:path] }).to eq(%w[/json/f0401 /json/g0401])
      expect(amego.data.first).to include("BuyerIdentifier" => "0000000000", "BuyerName" => "王小明",
                                          "TaxAmount" => 5, "TotalAmount" => 95)
      expect(amego.data.first["ProductItem"].first["OriginalInvoiceDate"])
        .to eq(issued.invoice_datetime.strftime("%Y%m%d"))
      expect(result).to have_attributes(allowance_number: "AL_X", invoice_number: issued.invoice_number,
                                        total_amount: 100, allowance_date: Einvoice::Taipei.today)
    end

    it "queries the invoice for buyer_name when the reference has none" do
      issued = provider.issue(issue_input)
      credit(issued, invoice: issued.reference.with(buyer_name: nil))

      expect(amego.path(-2)).to eq("/json/invoice_query")
      expect(amego.path).to eq("/json/g0401")
      expect(amego.data.first).to include("BuyerIdentifier" => "0000000000", "BuyerName" => "王小明")
    end

    it "takes the buyer's name from a stored reference hash, without a query" do
      issued = provider.issue(issue_input)
      stored = JSON.parse(JSON.generate(issued.reference.to_h))
      credit(issued, invoice: stored.merge("buyer_name" => "李四"))
      expect(amego.requests.map { |r| r[:path] }).to eq(%w[/json/f0401 /json/g0401])
      expect(amego.data.first["BuyerName"]).to eq("李四")
    end

    it "ignores provider_options[:buyer_name]" do
      issued = provider.issue(issue_input)
      credit(issued, provider_options: { buyer_name: "李四" })
      expect(amego.data.first["BuyerName"]).to eq(issued.reference.buyer_name)

      issued2 = provider.issue(issue_input.merge(order_id: "ORDER_2"))
      credit(issued2, allowance_id: "AL_Y", invoice: issued2.reference.with(buyer_name: nil),
                      provider_options: { buyer_name: "李四" })
      expect(amego.path(-2)).to eq("/json/invoice_query")
      expect(amego.data.first["BuyerName"]).to eq(issued2.reference.buyer_name)
    end

    it "takes the date from the query when the reference has none" do
      issued = provider.issue(issue_input)
      credit(issued, invoice: issued.reference.with(invoice_datetime: nil))

      expect(amego.path(-2)).to eq("/json/invoice_query")
      expect(amego.data.first["ProductItem"].first["OriginalInvoiceDate"])
        .to eq(issued.invoice_datetime.strftime("%Y%m%d"))
    end

    it "falls back to invoice_list (walking pages) when invoice_query fails with code 51 past 180 days" do
      old_time = Time.new(2025, 1, 1, 10, 46, 14, "+08:00")
      allow(Time).to receive(:now).and_return(old_time)
      issued = provider.issue(issue_input.merge(buyer: { name: "客人", ubn: "53538851" },
                                                amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }))
      allow(Time).to receive(:now).and_call_original

      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_query")
        .to_return(body: JSON.generate("code" => 51, "msg" => "該發票超過查詢期限"))

      page_calls = 0
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_list").to_return do |request|
        form = URI.decode_www_form(request.body).to_h
        data = JSON.parse(form["data"])
        expect(data).to include("date_select" => 1, "date_start" => "20250101", "date_end" => "20250101",
                                "limit" => 500)
        page_calls += 1
        row = if data["page"] == 1
                { "invoice_number" => "AA00000001", "buyer_identifier" => "0000000000", "buyer_name" => "別人" }
              else
                { "invoice_number" => issued.invoice_number, "invoice_date" => 20_250_101,
                  "invoice_time" => "10:46:14", "buyer_identifier" => "53538851", "buyer_name" => "客人" }
              end
        { status: 200, headers: { "Content-Type" => "application/json" },
          body: JSON.generate("code" => 0, "msg" => "", "page_total" => 2, "page_now" => data["page"],
                              "data_total" => 2, "data" => [row]) }
      end

      ref = Einvoice::InvoiceReference.new(number: issued.invoice_number, invoice_datetime: old_time,
                                           tax_type: Einvoice::TaxType::TAXABLE, tax_rate: Rational(5, 100))
      credit(nil, invoice: ref)

      expect(page_calls).to eq(2)
      expect(amego.path).to eq("/json/g0401")
      expect(amego.data.first).to include("BuyerIdentifier" => "53538851", "BuyerName" => "客人")
      expect(amego.data.first["ProductItem"].first["OriginalInvoiceDate"]).to eq("20250101")
    end

    it "raises ProviderError LOOKUP_FAILED when code 51 has no date, invoice is absent, or invoice_list errors" do
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_query")
        .to_return(body: JSON.generate("code" => 51, "msg" => "該發票超過查詢期限"))

      no_date = { number: "QK12345600", tax_type: "TAXABLE", tax_rate: "0.05" }
      expect { credit(nil, invoice: no_date) }.to raise_error(Einvoice::ProviderError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::LOOKUP_FAILED)
      }

      with_date = { number: "QK12345600", invoice_datetime: "2025-01-01", tax_type: "TAXABLE", tax_rate: "0.05" }
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_list")
        .to_return(body: JSON.generate("code" => 0, "msg" => "", "page_total" => 0, "page_now" => 1,
                                        "data_total" => 0, "data" => []))
      expect { credit(nil, invoice: with_date) }.to raise_error(Einvoice::ProviderError, /was not found on 20250101/) { |e|
        expect(e.reason).to eq(Einvoice::Reason::LOOKUP_FAILED)
      }

      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_list")
        .to_return(body: JSON.generate("code" => 34, "msg" => "日期格式錯誤"))
      expect { credit(nil, invoice: with_date) }.to raise_error(Einvoice::ProviderError, /looking them up failed/) { |e|
        expect(e.reason).to eq(Einvoice::Reason::LOOKUP_FAILED)
      }
    end

    it "blames Amego when the invoice it finds has no date" do
      issued = provider.issue(issue_input)
      found = { "invoice_number" => issued.invoice_number, "buyer_name" => "王小明", "tax_amount" => 0,
                "total_amount" => 100 }
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/invoice_query")
        .to_return(body: JSON.generate("code" => 0, "msg" => "", "data" => found))
      expect { credit(issued, invoice: issued.reference.with(invoice_datetime: nil)) }
        .to raise_error(Einvoice::ProviderError, /the invoice found by number has none/) { |error|
          expect(error.reason).to eq(Einvoice::Reason::LOOKUP_FAILED)
        }
    end

    it "blames Amego, not the caller, when the lookup fails" do
      reference = { number: "ZZ00000000", tax_type: "TAXABLE", tax_rate: "0.05" }
      expect { credit(nil, invoice: reference) }.to raise_error(Einvoice::ProviderError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::LOOKUP_FAILED)
      }
    end

    it "maps a reused allowance number to a ConflictError" do
      issued = provider.issue(issue_input)
      small = { amount: { sales_amount: 10, tax_amount: 0, total_amount: 10 },
                items: [{ description: "a", quantity: 1, unit_price: 10, amount: 10 }] }
      credit(issued, **small)
      expect { credit(issued, **small) }.to raise_error(Einvoice::ConflictError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::DUPLICATE_ALLOWANCE)
      }
    end
  end

  it "refuses to void an invoice with a live allowance" do
    issued = provider.issue(issue_input)
    credit(issued)
    expect { provider.void({ invoice: issued.reference, reason: "取消" }) }
      .to raise_error(Einvoice::ConflictError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::VOID_BLOCKED_BY_ALLOWANCE)
      }
  end

  describe "#validate_carrier" do
    it "asks barcode whether a mobile barcode is registered" do
      expect(provider.validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })).to be(true)
      expect(amego.path).to eq("/json/barcode")
      expect(amego.data).to eq("barCode" => "/ABC1234")
      expect(provider.validate_carrier({ type: "MOBILE_BARCODE", code: FakeAmego::UNREGISTERED })).to be(false)
    end

    it "maps a malformed barcode to a ValidationError" do
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/barcode")
        .to_return(body: JSON.generate("code" => 9_000_112, "msg" => "手機條碼格式錯誤"))
      expect { provider.validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" }) }
        .to raise_error(Einvoice::ValidationError)
    end

    it "checks a mobile barcode only" do
      expect { provider.validate_carrier({ type: "CITIZEN_CERTIFICATE", code: "TP12345678901234" }) }
        .to raise_error(Einvoice::UnsupportedError, /mobile barcode only/)
    end
  end

  it "reaches other endpoints through #raw" do
    stub_request(:post, "#{FakeAmego::BASE_URL}/json/barcode").to_return(body: JSON.generate("code" => 0, "msg" => ""))
    expect(provider.raw("/json/barcode", { barCode: "/ABC1234" })).to eq("code" => 0, "msg" => "")

    result = provider.raw("/json/lottery_type")
    expect(result).to eq("code" => 0, "msg" => "", "data" => [{ "type" => 11, "name" => "特別獎(1,000萬)" }])
    expect(amego.form["data"]).to eq("")
  end

  it "maps unregistered barcode 9000113 to NotFoundError on #raw while validate_carrier returns false" do
    expect { provider.raw("/json/barcode", { barCode: FakeAmego::UNREGISTERED }) }
      .to raise_error(Einvoice::NotFoundError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::CARRIER_NOT_REGISTERED)
        expect(error.raw_code).to eq("9000113")
      }
    expect(provider.validate_carrier({ type: "MOBILE_BARCODE", code: FakeAmego::UNREGISTERED })).to be(false)
  end

  describe "mode: and #server_time" do
    it "forwards mode: to the client and delegates server_time" do
      expect { described_class.new(ban: "53538851", app_key: "prod-key") }
        .to raise_error(Einvoice::ValidationError, /TEST mode/)
      expect { described_class.new(**Einvoice::Amego::SANDBOX, mode: Einvoice::ProviderMode::PRODUCTION) }
        .to raise_error(Einvoice::ValidationError, /PRODUCTION mode/)

      prod = described_class.new(ban: "53538851", app_key: "prod-key", mode: Einvoice::ProviderMode::PRODUCTION)
      expect(prod.client.mode).to eq(Einvoice::ProviderMode::PRODUCTION)

      time = provider.server_time
      expect(time).to be_a(Time)
      expect(time.utc_offset).to eq(8 * 3600)
    end
  end

  describe "#remaining_numbers" do
    it "sums active auto-assigned leaves for the period and default TrackApiCode" do
      expect(provider.remaining_numbers(date: Date.new(2026, 12, 11))).to eq(110)
      expect(amego.path).to eq("/json/track_all")
      expect(amego.data).to eq("Year" => 2026, "Period" => 5)
    end

    it "filters by track_api_code and maps each bimonthly period (0..5)" do
      expect(provider.remaining_numbers(date: Date.new(2026, 1, 15), track_api_code: "WYI")).to eq(40)
      expect(amego.data).to eq("Year" => 2026, "Period" => 0)
    end

    it "raises ProviderError when Amego returns an invalid range or position" do
      stub_request(:post, "#{FakeAmego::BASE_URL}/json/track_all").to_return(
        body: JSON.generate("code" => 0, "msg" => "",
                            "data" => [{ "layer" => 3, "category" => 1, "status" => 1, "TrackApiCode" => "",
                                         "start" => "00000100", "end" => "00000010", "now" => "" }])
      )
      expect { provider.remaining_numbers }.to raise_error(Einvoice::ProviderError, /invalid track range/)

      stub_request(:post, "#{FakeAmego::BASE_URL}/json/track_all").to_return(
        body: JSON.generate("code" => 0, "msg" => "",
                            "data" => [{ "layer" => 3, "category" => 1, "status" => 1, "TrackApiCode" => "",
                                         "start" => "00000000", "end" => "00000099", "now" => "bad" }])
      )
      expect { provider.remaining_numbers }.to raise_error(Einvoice::ProviderError, /invalid track position/)

      # Below start - 1, or past end.
      %w[00000098 00000200].each do |now|
        stub_request(:post, "#{FakeAmego::BASE_URL}/json/track_all").to_return(
          body: JSON.generate("code" => 0, "msg" => "",
                              "data" => [{ "layer" => 3, "category" => 1, "status" => 1, "TrackApiCode" => "",
                                           "start" => "00000100", "end" => "00000199", "now" => now }])
        )
        expect { provider.remaining_numbers }.to raise_error(Einvoice::ProviderError, /invalid track position/)
      end
    end

    it "accepts a position from start - 1 (none issued) to end (all issued)" do
      { "00000099" => 100, "00000150" => 49, "00000199" => 0 }.each do |now, remaining|
        stub_request(:post, "#{FakeAmego::BASE_URL}/json/track_all").to_return(
          body: JSON.generate("code" => 0, "msg" => "",
                              "data" => [{ "layer" => 3, "category" => 1, "status" => 1, "TrackApiCode" => "",
                                           "start" => "00000100", "end" => "00000199", "now" => now }])
        )
        expect(provider.remaining_numbers).to eq(remaining)
      end
    end
  end
end
