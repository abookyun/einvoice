# frozen_string_literal: true

RSpec.describe Einvoice::Number do
  describe "reading a provider response" do
    def read(method, value)
      described_class.public_send(method, value, field: "total", provider: "ecpay", raw: { "total" => value })
    end

    it "reads the same forms as the input, and a missing value as nil" do
      expect(read(:response, "100")).to eq(100)
      expect(read(:response, 100.0)).to eq(100)
      expect(read(:response, " 0.5 ")).to eq(Rational(1, 2))
      expect(read(:response, nil)).to be_nil
      expect(read(:response, "")).to be_nil
      expect(read(:response, "  ")).to be_nil
    end

    it "raises ProviderError for a value that is not a number, and keeps the response" do
      %w[abc 5abc].each do |bad|
        expect { read(:response, bad) }
          .to raise_error(Einvoice::ProviderError, /ecpay response has a total that is not a number/) { |error|
            expect(error).to have_attributes(provider: "ecpay", raw: { "total" => bad })
          }
      end
      expect { read(:response_plain, "abc") }
        .to raise_error(Einvoice::ProviderError) { |error| expect(error.raw).to eq("total" => "abc") }
    end

    it "gives the numbers of an item as an Integer or a Float" do
      expect(read(:response_plain, "2.0")).to eql(2)
      expect(read(:response_plain, 33.3333333)).to eql(33.3333333)
      expect(read(:response_plain, nil)).to be_nil
    end

    it "needs a whole number for a total, and does not cut off its decimals" do
      expect(read(:response_integer!, 100.0)).to eql(100)
      cases = [["99.6", /not a whole number: "99.6"/], [nil, /ecpay response has no total/], ["x", /not a number/]]
      cases.each do |bad, message|
        expect { read(:response_integer!, bad) }.to raise_error(Einvoice::ProviderError, message) { |error|
          expect(error).to have_attributes(provider: "ecpay", raw: { "total" => bad })
        }
      end
    end

    it "gives a value for a missing total only when asked to" do
      read = lambda do |value|
        described_class.response_integer!(value, field: "total", provider: "x", raw: {}, if_missing: 0)
      end
      expect(read.call(nil)).to eq(0)
      expect(read.call("")).to eq(0)
      expect(read.call("7")).to eq(7)
      expect { read.call("7.5") }.to raise_error(Einvoice::ProviderError, /not a whole number/)
    end
  end
end
