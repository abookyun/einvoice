# frozen_string_literal: true

RSpec.describe Einvoice::Amego::Client do
  subject(:client) { described_class.new(ban: "12345678", app_key: "key", base_url: base_url, clock: clock) }

  let(:base_url) { "https://amego.test/" }
  let(:clock) { -> { Time.at(1_729_000_000) } }

  it_behaves_like "a provider client" do
    let(:client) { described_class.new(ban: "12345678", app_key: "s3cret-app-key", base_url: "https://amego.test") }
    let(:stub_host) { /amego\.test/ }
    let(:secrets) { ["s3cret-app-key"] }
    let(:error_body) { JSON.generate("code" => 71, "msg" => "查無資料") }
    let(:error_class) { Einvoice::NotFoundError }
    let(:success_body) { JSON.generate("code" => 0, "msg" => "") }

    def send_request = client.request("/json/f0401", {})
    def build_client(base_url:) = described_class.new(ban: "12345678", app_key: "k", base_url: base_url)
  end

  def respond_with(body, status = 200)
    stub_request(:post, %r{\Ahttps://amego\.test/json/})
      .to_return(status: status, headers: { "Content-Type" => "application/json" },
                 body: body.is_a?(String) ? body : JSON.generate(body))
  end

  def sent_form
    form = nil
    expect(a_request(:post, %r{amego\.test}).with { |request| form = URI.decode_www_form(request.body).to_h })
      .to have_been_made
    form
  end

  it "needs a ban and an app key" do
    expect { described_class.new(ban: "", app_key: "k") }.to raise_error(Einvoice::ValidationError)
    expect { described_class.new(ban: "1", app_key: nil) }.to raise_error(Einvoice::ValidationError)
  end

  it "defaults to Amego's one host" do
    sandbox = described_class.new(**Einvoice::Amego::SANDBOX)
    expect(sandbox.base_url).to eq("https://invoice-api.amego.tw")
    expect(sandbox.mode).to eq(Einvoice::ProviderMode::TEST)

    prod = described_class.new(ban: "53538851", app_key: "prod-key", mode: Einvoice::ProviderMode::PRODUCTION)
    expect(prod.base_url).to eq("https://invoice-api.amego.tw")
    expect(prod.mode).to eq(Einvoice::ProviderMode::PRODUCTION)
  end

  describe "#request" do
    it "posts the form envelope, signed over the JSON before URL encoding" do
      respond_with("code" => 0, "msg" => "")

      client.request("/json/f0501", [{ "CancelInvoiceNumber" => "AB12345678", "CancelReason" => "取消 訂單" }])

      form = sent_form
      data = '[{"CancelInvoiceNumber":"AB12345678","CancelReason":"取消 訂單"}]'
      expect(form).to eq("invoice" => "12345678", "data" => data, "time" => "1729000000",
                         "sign" => Digest::MD5.hexdigest("#{data}1729000000key"))
      expect(a_request(:post, "https://amego.test/json/f0501")
        .with(headers: { "Content-Type" => "application/x-www-form-urlencoded" })).to have_been_made
    end

    it "posts an empty data string and signs it when payload is omitted or nil" do
      respond_with("code" => 0, "msg" => "", "data" => [{ "type" => 11, "name" => "特別獎" }])

      expect(client.request("/json/lottery_type")["data"].first["type"]).to eq(11)
      expect(sent_form).to eq("invoice" => "12345678", "data" => "", "time" => "1729000000",
                              "sign" => Digest::MD5.hexdigest("1729000000key"))

      WebMock.reset_executed_requests!
      client.request("/json/lottery_type", nil)
      expect(sent_form).to eq("invoice" => "12345678", "data" => "", "time" => "1729000000",
                              "sign" => Digest::MD5.hexdigest("1729000000key"))
    end

    it "returns the body on code 0" do
      respond_with("code" => 0, "msg" => "", "invoice_number" => "AB12345678")
      expect(client.request("/json/f0401", {})["invoice_number"]).to eq("AB12345678")
    end

    it "raises the mapped error, keeping the raw code and message" do
      respond_with("code" => 71, "msg" => "查無資料")

      expect { client.request("/json/invoice_query", {}) }.to raise_error(Einvoice::NotFoundError) { |error|
        expect(error.message).to eq("查無資料")
        expect(error.raw_code).to eq("71")
        expect(error.provider).to eq("amego")
      }
    end

    it "names the code when the message is empty" do
      respond_with("code" => 99, "msg" => "")
      expect { client.request("/json/f0401", {}) }.to raise_error(Einvoice::ProviderError, /code 99/)
    end

    it "raises ProviderError on JSON without a code" do
      respond_with("ok" => true)
      expect { client.request("/json/f0401", {}) }.to raise_error(Einvoice::ProviderError, /unexpected/)
    end
  end

  # The Python sample on https://invoice.amego.tw/api_doc/example says: "此範例
  # md5 結果為 f53a336934b2af0589b845638d1495cc". Its data is the JSON from
  # Python's json.dumps(indent=0), and its time is in a comment (1628136135).
  # Amego signs the string as sent, so the JSON layout is part of the input.
  describe "#sign, against Amego's published sample" do
    it "gives the md5 that the sample prints" do
      items = [{ "Description" => "測試商品1", "Quantity" => "1", "UnitPrice" => "170", "Amount" => "170",
                 "Remark" => "", "TaxType" => "1" },
               { "Description" => "會員折抵", "Quantity" => "1", "UnitPrice" => "-2", "Amount" => "-2",
                 "Remark" => "", "TaxType" => "1" }]
      invoice = { "OrderId" => "A20200817105934", "BuyerIdentifier" => "28080623", "BuyerName" => "光貿科技有限公司",
                  "NPOBAN" => "", "ProductItem" => items, "SalesAmount" => "160", "FreeTaxSalesAmount" => "0",
                  "ZeroTaxSalesAmount" => "0", "TaxType" => "1", "TaxRate" => "0.05", "TaxAmount" => "8",
                  "TotalAmount" => "168" }
      # Python's json.dumps(indent=0): a newline after each { , [ and item, and
      # \uXXXX for every non-ASCII character.
      data = JSON.pretty_generate(invoice, indent: "", ascii_only: true)
      sample = described_class.new(ban: "12345678", app_key: Einvoice::Amego::SANDBOX[:app_key])

      expect(sample.sign(data, "1628136135")).to eq("f53a336934b2af0589b845638d1495cc")
    end
  end

  describe ".encode_form" do
    it "writes a space as %20, which both of PHP's decoders read as a space" do
      expect(described_class.encode_form("data" => "a b+c")).to eq("data=a%20b%2Bc")
    end
  end

  describe "Einvoice::Amego.sandbox? and mode:" do
    it "identifies the shared test account by its BAN alone" do
      expect(Einvoice::Amego.sandbox?(ban: Einvoice::Amego::SANDBOX[:ban])).to be(true)
      expect(Einvoice::Amego.sandbox?(ban: "53538851")).to be(false)
      expect(Einvoice::Amego.sandbox?(ban: nil)).to be(false)
    end

    it "checks the BAN whatever the key" do
      expect(described_class.new(ban: Einvoice::Amego::SANDBOX[:ban], app_key: "other-key").mode)
        .to eq(Einvoice::ProviderMode::TEST)
      expect(described_class.new(ban: "53538851", app_key: Einvoice::Amego::SANDBOX[:app_key], mode: :production).mode)
        .to eq(Einvoice::ProviderMode::PRODUCTION)
    end

    it "checks the BAN whatever the base_url" do
      [nil, "https://invoice-api.amego.tw", "https://amego.test"].each do |base_url|
        expect { described_class.new(ban: "53538851", app_key: "prod-key", base_url: base_url) }
          .to raise_error(Einvoice::ValidationError, /TEST mode takes only the shared test account/)
        expect { described_class.new(**Einvoice::Amego::SANDBOX, mode: :production, base_url: base_url) }
          .to raise_error(Einvoice::ValidationError, /PRODUCTION mode refuses the shared test account/)
      end
    end

    it "validates mode against the shared test account" do

      expect { described_class.new(**Einvoice::Amego::SANDBOX, mode: Einvoice::ProviderMode::PRODUCTION) }
        .to raise_error(Einvoice::ValidationError, /PRODUCTION mode refuses the shared test account/)
      expect { described_class.new(**Einvoice::Amego::SANDBOX, mode: :production, base_url: "https://amego.test") }
        .to raise_error(Einvoice::ValidationError, /PRODUCTION mode refuses the shared test account/)

      expect { described_class.new(**Einvoice::Amego::SANDBOX, mode: :staging) }
        .to raise_error(Einvoice::ValidationError, /Unknown Amego mode/)
    end
  end

  describe "#server_time" do
    it "fetches GET /json/time without signing and returns a Time in Taipei (+08:00)" do
      stub_request(:get, "https://amego.test/json/time")
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: JSON.generate("timestamp" => 1_796_933_797, "text" => "2026/12/11 04:16:37"))

      time = client.server_time
      expect(time).to eq(Time.at(1_796_933_797))
      expect(time.utc_offset).to eq(8 * 3600)
    end

    it "raises NetworkError on HTTP 5xx, HTTP 429, or connection failure" do
      stub_request(:get, "https://amego.test/json/time").to_return(status: 503, body: "<html>unavailable</html>")
      expect { client.server_time }.to raise_error(Einvoice::NetworkError)

      stub_request(:get, "https://amego.test/json/time").to_return(status: 429, body: JSON.generate("error" => "slow"))
      expect { client.server_time }.to raise_error(Einvoice::NetworkError) { |error|
        expect(error.reason).to eq(Einvoice::Reason::RATE_LIMITED)
      }

      stub_request(:get, "https://amego.test/json/time").to_timeout
      expect { client.server_time }.to raise_error(Einvoice::NetworkError)
    end

    it "raises ProviderError on unexpected JSON or missing timestamp" do
      stub_request(:get, "https://amego.test/json/time").to_return(status: 200, body: "not-json")
      expect { client.server_time }.to raise_error(Einvoice::ProviderError, /non-JSON/)

      stub_request(:get, "https://amego.test/json/time").to_return(status: 200, body: JSON.generate("ok" => true))
      expect { client.server_time }.to raise_error(Einvoice::ProviderError, /unexpected time/)
    end
  end
end
