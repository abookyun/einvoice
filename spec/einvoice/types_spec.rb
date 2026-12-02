# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Einvoice unified types" do
  describe Einvoice::Buyer do
    it "defaults every field to nil" do
      expect(described_class.new.to_h).to eq(
        name: nil, ubn: nil, email: nil, address: nil, phone: nil
      )
    end

    it "is a business buyer only when a ubn is present" do
      expect(described_class.new(ubn: "53538851").business?).to be(true)
      expect(described_class.new(ubn: "").business?).to be(false)
      expect(described_class.new(email: "b@x.com").business?).to be(false)
    end
  end

  describe Einvoice::InvoiceItem do
    it "requires the core fields and defaults the optional ones" do
      item = described_class.new(description: "商品一", quantity: 1, unit_price: 100, amount: 100)
      expect(item.tax_type).to be_nil
      expect(item.remark).to be_nil
      expect { described_class.new(description: "x", quantity: 1, unit_price: 1) }
        .to raise_error(ArgumentError)
    end
  end

  describe Einvoice::IssueInvoiceInput do
    let(:base) do
      {
        order_id: "ORDER_1",
        buyer: Einvoice::Buyer.new(email: "b@x.com"),
        items: [Einvoice::InvoiceItem.new(description: "商品一", quantity: 1, unit_price: 100, amount: 100)],
        amount: Einvoice::AmountSummary.new(sales_amount: 100, tax_amount: 0, total_amount: 100),
        tax_type: Einvoice::TaxType::TAXABLE,
        price_mode: Einvoice::PriceMode::TAX_INCLUSIVE
      }
    end

    it "derives category from the buyer's ubn when not set explicitly" do
      expect(described_class.new(**base).resolved_category).to eq(:b2c)
      b2b = described_class.new(**base, buyer: Einvoice::Buyer.new(ubn: "53538851"))
      expect(b2b.resolved_category).to eq(:b2b)
    end

    it "honours an explicit category over the derived one" do
      input = described_class.new(**base, category: Einvoice::InvoiceCategory::B2B)
      expect(input.resolved_category).to eq(:b2b)
    end

    it "is immutable and supports #with and pattern matching" do
      input = described_class.new(**base)
      expect { input.instance_variable_set(:@order_id, "x") }.to raise_error(FrozenError)
      expect(input.with(order_id: "ORDER_2").order_id).to eq("ORDER_2")
      input => { order_id:, tax_type: }
      expect([order_id, tax_type]).to eq(["ORDER_1", :taxable])
    end

    it "gives each item the invoice's tax type unless the item has its own" do
      items = [base[:items].first, base[:items].first.with(tax_type: Einvoice::TaxType::TAX_FREE)]
      input = described_class.new(**base, items: items)
      expect(input.item_tax_types).to eq(%i[taxable tax_free])
      expect(input.resolved_tax_type).to eq(Einvoice::TaxType::MIXED)
      expect(input.items.first.tax_type).to be_nil
    end

    # A value object built with .new has not been through Input, so its rate
    # can be nil. With no taxed line, that rate is 0.
    it "computes the breakdown of an untaxed input that gives no rate" do
      %w[TAX_INCLUSIVE TAX_EXCLUSIVE].each do |mode|
        input = described_class.new(**base, tax_type: Einvoice::TaxType::TAX_FREE, price_mode: mode.downcase.to_sym)
        expect(input.tax_breakdown).to have_attributes(tax_amount: 0, total_amount: 100)
      end
    end

    it "resolves to the shared tax type when the items agree" do
      expect(described_class.new(**base).resolved_tax_type).to eq(Einvoice::TaxType::TAXABLE)
    end
  end

  describe Einvoice::AllowanceInput do
    let(:item) { Einvoice::InvoiceItem.new(description: "商品一", quantity: 1, unit_price: 100, amount: 100) }

    def allowance(items, tax_type)
      described_class.new(invoice: nil, allowance_id: "A1", items: items, price_mode: Einvoice::PriceMode::TAX_INCLUSIVE,
                          tax_type: tax_type, tax_rate: Rational(5, 100))
    end

    it "gives each item the allowance's tax type unless the item has its own" do
      input = allowance([item, item.with(tax_type: Einvoice::TaxType::ZERO_RATED)], Einvoice::TaxType::TAXABLE)
      expect(input.item_tax_types).to eq(%i[taxable zero_rated])
      expect(input.resolved_tax_type).to eq(Einvoice::TaxType::MIXED)
    end

    it "resolves a MIXED allowance to the one tax type its items share" do
      input = allowance([item.with(tax_type: Einvoice::TaxType::TAXABLE)], Einvoice::TaxType::MIXED)
      expect(input.resolved_tax_type).to eq(Einvoice::TaxType::TAXABLE)
    end
  end

  describe Einvoice::TaxType do
    describe ".fill_items" do
      let(:item) { Einvoice::InvoiceItem.new(description: "商品一", quantity: 1, unit_price: 100, amount: 100) }
      let(:zero) { item.with(tax_type: Einvoice::TaxType::ZERO_RATED) }

      it "gives the invoice's type to the items without one" do
        filled = described_class.fill_items([item, zero], Einvoice::TaxType::TAXABLE)
        expect(filled.map(&:tax_type)).to eq(%i[taxable zero_rated])
      end

      it "leaves the items as they are on a MIXED or an unknown invoice" do
        expect(described_class.fill_items([item, zero], Einvoice::TaxType::MIXED)).to eq([item, zero])
        expect(described_class.fill_items([item], nil)).to eq([item])
      end
    end
  end

  describe "enums" do
    it "expose their members as frozen symbol lists" do
      expect(Einvoice::TaxType::ALL).to eq(%i[taxable zero_rated tax_free special])
      expect(Einvoice::CarrierType::MEMBER).to eq(:member)
      expect(Einvoice::InvoiceStatus::ALL).to be_frozen
    end
  end
end
