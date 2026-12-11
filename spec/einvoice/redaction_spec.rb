# frozen_string_literal: true

require "spec_helper"
require "pp"

RSpec.describe Einvoice::Redaction do
  describe "results" do
    let(:result) do
      Einvoice::QueryInvoiceResult.new(
        invoice_number: "AB12345678", invoice_datetime: nil, random_code: "1234", order_id: "O1",
        status: :issued, amount: nil, buyer: nil, items: [], tax_type: nil, tax_rate: nil,
        raw: { "IIS_Customer_Name" => "王小明" }
      )
    end

    it "hides raw in inspect, to_s and pp" do
      [result.inspect, result.to_s, PP.pp(result, +"")].each do |text|
        expect(text).to include("raw=[FILTERED]", 'invoice_number="AB12345678"')
        expect(text).not_to include("王小明")
      end
    end

    it "keeps raw readable" do
      expect(result.raw).to eq("IIS_Customer_Name" => "王小明")
    end

    it "hides the buyer's personal data, in a result and in an input" do
      buyer = Einvoice::Buyer.new(name: "王小明", ubn: "53538851", email: "ming@example.com", phone: "0912345678")
      input = Einvoice::Input.issue({
        order_id: "O1", buyer: buyer, tax_type: :taxable, price_mode: :tax_inclusive,
        items: [{ description: "x", quantity: 1, unit_price: 105, amount: 105 }],
        amount: { sales_amount: 100, tax_amount: 5, total_amount: 105 }
      })
      [result.with(buyer: buyer), input, buyer].each do |value|
        [value.inspect, value.to_s, PP.pp(value, +"")].each do |text|
          expect(text).to include('ubn="53538851"', "name=[FILTERED]", "address=nil")
          expect(text).not_to include("王小明", "ming@example.com", "0912345678")
        end
      end
      expect(buyer.name).to eq("王小明")
    end

    it "hides buyer_name in InvoiceReference and IssueInvoiceResult inspect, to_s and pp" do
      issue_result = Einvoice::IssueInvoiceResult.new(
        invoice_number: "AB12345678", invoice_datetime: nil, random_code: "1234", order_id: "O1",
        total_amount: 100, buyer_ubn: "53538851", buyer_name: "王小明",
        tax_type: :taxable, tax_rate: Rational(5, 100), status: :issued, raw: { "secret" => "x" }
      )
      ref = issue_result.reference

      [issue_result, ref].each do |value|
        [value.inspect, value.to_s, PP.pp(value, +"")].each do |text|
          expect(text).to include('buyer_ubn="53538851"', "buyer_name=[FILTERED]")
          expect(text).not_to include("王小明")
        end
      end
      expect(ref.buyer_name).to eq("王小明")
      expect(ref.to_h[:buyer_name]).to eq("王小明")

      expect(ref.with(buyer_name: nil).inspect).to include("buyer_name=nil")
      expect(issue_result.with(buyer_name: nil).inspect).to include("buyer_name=nil")
    end
  end

  describe "an ECPay client" do
    it "hides the HashKey and HashIV" do
      client = Einvoice::ECPay::Client.new(**Einvoice::ECPay::SANDBOX)
      text = Einvoice::ECPay::Provider.new(**Einvoice::ECPay::SANDBOX).inspect + client.to_s

      expect(text).to include("hash_key=[FILTERED]", 'merchant_id="2000132"')
      expect(text).not_to include(Einvoice::ECPay::SANDBOX[:hash_key], Einvoice::ECPay::SANDBOX[:hash_iv])
    end
  end

  describe ".base_url!" do
    def check(url)
      described_class.base_url!(url, provider: "x")
    end

    it "accepts https, and http for localhost" do
      expect(check("https://einvoice.example")).to eq("https://einvoice.example")
      expect(check("http://localhost:3000")).to eq("http://localhost:3000")
      expect(check("http://127.0.0.1")).to eq("http://127.0.0.1")
    end

    it "drops a trailing slash and returns a frozen string" do
      url = check("https://einvoice.example/gateway/")
      expect(url).to eq("https://einvoice.example/gateway")
      expect(url).to be_frozen

      local = check("http://localhost:3000/")
      expect(local).to eq("http://localhost:3000")
      expect(local).to be_frozen
    end

    # A client appends its path, so a query or a fragment would end up in the
    # middle of the request path.
    it "refuses a query or a fragment" do
      expect { check("https://einvoice.example/gw?region=tw") }
        .to raise_error(Einvoice::ValidationError, /query or a fragment/)
      expect { check("https://einvoice.example/gw#top") }
        .to raise_error(Einvoice::ValidationError, /query or a fragment/)
    end

    it "refuses plain http to another host, and other schemes on localhost" do
      expect { check("http://einvoice.example") }
        .to raise_error(Einvoice::ValidationError, /base_url must use https/)
      expect { check("ftp://localhost") }
        .to raise_error(Einvoice::ValidationError, /base_url must use https/)
    end

    # inspect prints the base URL, so a user and password in it would leak.
    it "refuses a URL with a user or password" do
      expect { check("https://user:secret@einvoice.example") }
        .to raise_error(Einvoice::ValidationError, /must not contain a user or password/) { |e|
          expect(e.message).not_to include("secret")
        }
      expect { check("https://user:secret@exa mple") }
        .to raise_error(Einvoice::ValidationError, /not a valid URL/) { |e| expect(e.message).not_to include("secret") }
    end

    it "refuses a value that is not a URL" do
      expect { check("https://") }.to raise_error(Einvoice::ValidationError, /must use https/)
      expect { check("http://exa mple") }.to raise_error(Einvoice::ValidationError, /not a valid URL/)
    end

    it "is checked when an adapter is built" do
      expect { Einvoice::ECPay::Provider.new(**Einvoice::ECPay::SANDBOX, base_url: "http://ecpay.example") }
        .to raise_error(Einvoice::ValidationError)
      expect { Einvoice::MOF::DonationCodes.new(base_url: "http://mof.example") }
        .to raise_error(Einvoice::ValidationError)
    end
  end
end
