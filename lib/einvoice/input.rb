# frozen_string_literal: true

module Einvoice
  # Coerces a plain Hash (symbol- or string-keyed — e.g. a JSON fixture) into the
  # immutable value types, validating as it goes and raising
  # {ValidationError} on bad input. Adapters call these before mapping to their
  # wire format, so a malformed request fails the same way everywhere and never
  # reaches the network.
  #
  # A value object built with +.new+ goes through the same checks as a Hash:
  # Input turns it back into a Hash first. So whatever an adapter gets from
  # Input has passed every check, however the caller built it.
  #
  # Enum fields accept either the canonical symbol (+:taxable+) or a wire-style
  # string (+"TAXABLE"+, any case) — the bridge that lets the Ruby SDK consume
  # the same language-neutral fixtures as the TypeScript one.
  #
  # Deliberately dependency-free: a small hand-written validator, not a schema
  # library, keeping the core's runtime dependencies at zero.
  module Input
    # 統一編號 [mig 表 4-7].
    UBN_FORMAT = /\A\d{8}\z/
    # 手機條碼: "/" and 7 of 0-9 A-Z . + -. 自然人憑證: 2 letters and 14 digits.
    CARRIER_FORMATS = {
      CarrierType::MOBILE_BARCODE => %r{\A/[0-9A-Z.+-]{7}\z},
      CarrierType::CITIZEN_CERTIFICATE => /\A[A-Z]{2}\d{14}\z/
    }.freeze
    # MIG F0501 and G0501 allow a reason of 1 to 20 characters.
    MAX_REASON_LENGTH = 20
    # MIG 4.1 field lengths, checked here once so that every provider gets the
    # same answer [mig 表 4-2, 15-2, 15-5, 18-2]. A shorter limit of one
    # provider is that adapter's UnsupportedError.
    MIG_LENGTHS = {
      remark: 200, buyer_name: 60, buyer_address: 100, buyer_email: 400, buyer_phone: 26,
      carrier_code: 400, item_description: 500, item_unit: 6, item_remark: 120
    }.freeze
    # MIG 表 4-2: a consumer's name must not be 0 to 0000.
    ZERO_NAME = /\A0{1,4}\z/
    # MIG CustomsClearanceMarkEnum and ZeroTaxRateReasonEnum [mig 表 4-9, 4-19].
    CUSTOMS_CLEARANCE_MARKS = %w[1 2].freeze
    ZERO_TAX_RATE_REASONS = ("71".."79").to_a.freeze
    DEFAULT_VOID_ALLOWANCE_REASON = "作廢折讓"
    # The rates the MIG allows [mig 表 4-18].
    TAX_RATES = [0, Rational(1, 100), Rational(2, 100), Rational(5, 100), Rational(15, 100),
                 Rational(25, 100)].freeze
    # The general rate (一般稅額) is 5% to 10% [營業稅法第 10 條], and 0.05 is
    # the only MIG rate in that range. The other MIG rates are for special tax
    # (特種稅額) [第 11 至 13 條]. If the general rate changes, change it here.
    # Each adapter keeps its own check, because a provider may stay at 5%.
    TAXABLE_RATES = [Rational(5, 100)].freeze
    STANDARD_TAX_RATE = TAXABLE_RATES.first
    # A reference or an allowance can describe a mixed-tax invoice.
    REFERENCE_TAX_TYPES = (TaxType::ALL + [TaxType::MIXED]).freeze

    module_function

    def issue(input, provider: nil)
      h = hash!(unbuild(input), "input", provider)
      items = build_items(h[:items], provider)
      amount = build_amount(h[:amount], provider)
      buyer = build_buyer(h[:buyer], provider)
      tax_type = enum!(h[:tax_type], TaxType::ALL, :tax_type, provider)
      category = h[:category] && enum!(h[:category], InvoiceCategory::ALL, :category, provider)
      check_category!(category, buyer, provider)
      check_consumer_name!(category, buyer, provider)
      tax_rate = tax_rate!(h[:tax_rate], items, tax_type, provider)
      check_tax_rate!(tax_rate, items, tax_type, provider)
      parsed = IssueInvoiceInput.new(
        order_id: fetch!(h, :order_id, provider),
        buyer: buyer,
        items: items,
        amount: amount,
        tax_type: tax_type,
        price_mode: enum!(h[:price_mode], PriceMode::ALL, :price_mode, provider),
        tax_rate: tax_rate,
        category: category,
        carrier: build_carrier(h[:carrier], provider),
        donation: build_donation(h[:donation], provider),
        remark: length!(h[:remark], :remark, provider),
        currency: h[:currency],
        exchange_rate: h[:exchange_rate],
        customs_clearance_mark: code!(h[:customs_clearance_mark], CUSTOMS_CLEARANCE_MARKS,
                                      :customs_clearance_mark, provider),
        zero_tax_rate_reason: code!(h[:zero_tax_rate_reason], ZERO_TAX_RATE_REASONS,
                                    :zero_tax_rate_reason, provider),
        provider_options: h[:provider_options]
      )
      if parsed.amount.nil?
        parsed = parsed.with(amount: issue_amount(parsed, provider))
      else
        check_issue_amount!(parsed, provider)
      end
      check_zero_rated!(parsed, provider)
      parsed
    end

    def void(input, provider: nil)
      h = hash!(unbuild(input), "input", provider)
      VoidInvoiceInput.new(
        invoice: invoice_reference!(h[:invoice], provider, need_number: true),
        reason: reason!(fetch!(h, :reason, provider), provider),
        provider_options: h[:provider_options]
      )
    end

    # The tax type and rate come from the input, else from the invoice
    # reference. There is no default: an allowance taxed at the wrong rate is a
    # wrong filing. An allowance with no taxed line has rate 0.
    def allowance(input, provider: nil)
      h = hash!(unbuild(input), "input", provider)
      invoice = invoice_reference!(h[:invoice], provider, need_number: true)
      tax_type = h[:tax_type] ? enum!(h[:tax_type], REFERENCE_TAX_TYPES, :tax_type, provider) : invoice.tax_type
      fail!("tax_type is required, or invoice.tax_type in the reference", provider) if tax_type.nil?

      items = build_items(h[:items], provider)
      check_item_tax_types!(items, tax_type, provider)
      check_not_negative!(items, provider)
      check_whole_amounts!(items, provider)
      tax_rate = h[:tax_rate].nil? ? invoice.tax_rate : mig_rate!(h[:tax_rate], "tax_rate", provider)
      tax_rate ||= 0r if items.none? { |item| TaxType::TAXED.include?(item.tax_type || tax_type) }
      fail!("tax_rate is required, or invoice.tax_rate in the reference", provider) if tax_rate.nil?
      check_tax_rate!(tax_rate, items, tax_type, provider)

      parsed = AllowanceInput.new(
        invoice: invoice,
        allowance_id: fetch!(h, :allowance_id, provider),
        items: items,
        amount: build_amount(h[:amount], provider),
        price_mode: enum!(h[:price_mode], PriceMode::ALL, :price_mode, provider),
        tax_type: tax_type,
        tax_rate: tax_rate,
        provider_options: h[:provider_options]
      )
      if parsed.amount.nil?
        parsed = parsed.with(amount: allowance_amount(parsed, provider))
      else
        check_allowance_amount!(parsed, provider)
      end
      parsed
    end

    def void_allowance(input, provider: nil)
      h = hash!(unbuild(input), "input", provider)
      VoidAllowanceInput.new(
        allowance: allowance_reference!(h[:allowance], provider),
        reason: reason!(blank?(h[:reason]) ? DEFAULT_VOID_ALLOWANCE_REASON : h[:reason], provider),
        provider_options: h[:provider_options]
      )
    end

    def query(input, provider: nil)
      h = hash!(unbuild(input), "input", provider)
      invoice = invoice_reference!(h[:invoice], provider, need_number: false)
      if blank?(invoice.number) && blank?(invoice.order_id)
        fail!("query needs invoice.number or invoice.order_id", provider)
      end
      QueryInvoiceInput.new(invoice: invoice, provider_options: h[:provider_options])
    end

    # A carrier on its own, for Provider#validate_carrier.
    def carrier(input, provider: nil)
      fail!("carrier is required", provider) if input.nil?

      build_carrier(unbuild(input), provider)
    end

    # A value object back to the Hash it came from, all the way down, so it
    # takes the same path through the checks as a Hash. A reference becomes
    # its stored form (#to_h).
    def unbuild(value)
      case value
      when InvoiceReference, AllowanceReference then value.to_h
      when Data then value.to_h.transform_values { |field| unbuild(field) }
      when Hash then value.transform_values { |field| unbuild(field) }
      when Array then value.map { |item| unbuild(item) }
      else value
      end
    end

    # --- amounts ---------------------------------------------------------------

    # The items decide the totals. An invoice follows F0401: for a consumer the
    # tax is inside sales_amount and tax_amount is 0, for a business it is apart.
    # Either way the tax is round(taxable sales × tax_rate), so the same input
    # gets the same tax at every provider.
    def check_issue_amount!(input, provider)
      breakdown = input.tax_breakdown(provider: provider)
      amount = input.amount
      check_total!(amount, breakdown, provider)
      if input.resolved_category == InvoiceCategory::B2B
        check_tax!(amount, breakdown, input.tax_rate, provider)
      elsif !amount.tax_amount.zero?
        fail!("a B2C invoice has tax_amount 0 and the tax inside sales_amount (F0401), got tax_amount " \
              "#{amount.tax_amount}", provider)
      end
    end

    # The totals that the core derives when the caller gives no +amount+, by
    # the same rules that check a given one: F0401 for an invoice, G0401 for an
    # allowance.
    def issue_amount(input, provider)
      breakdown = input.tax_breakdown(provider: provider)
      total = breakdown.total_amount
      tax = input.resolved_category == InvoiceCategory::B2B ? breakdown.tax_amount : 0
      totals = { sales_amount: total - tax, tax_amount: tax, total_amount: total }
      # Discount lines can take the items below zero. A given amount cannot be
      # negative, so a derived one cannot be either.
      totals.each do |field, value|
        fail!("amount.#{field} must not be negative, got #{value}", provider) if value.negative?
      end
      AmountSummary.new(**totals)
    end

    def allowance_amount(input, provider)
      breakdown = input.tax_breakdown(provider: provider)
      AmountSummary.new(sales_amount: breakdown.total_amount - breakdown.tax_amount,
                        tax_amount: breakdown.tax_amount, total_amount: breakdown.total_amount)
    end

    # An allowance follows G0401: sales_amount excludes tax.
    def check_allowance_amount!(input, provider)
      breakdown = input.tax_breakdown(provider: provider)
      check_total!(input.amount, breakdown, provider)
      check_tax!(input.amount, breakdown, input.tax_rate, provider)
    end

    def check_total!(amount, breakdown, provider)
      return if amount.total_amount == breakdown.total_amount

      fail!("total_amount is #{amount.total_amount}, but the items add up to #{breakdown.total_amount} " \
            "with tax", provider)
    end

    def check_tax!(amount, breakdown, rate, provider)
      return if amount.tax_amount == breakdown.tax_amount

      fail!("tax_amount is #{amount.tax_amount}, but the tax of the items is #{breakdown.tax_amount} " \
            "(taxable #{breakdown.taxable_amount} at #{Number.plain(rate.to_r)})", provider)
    end

    # --- references ------------------------------------------------------------

    # An InvoiceReference, a Hash of its fields, or a plain invoice number.
    def invoice_reference!(value, provider, need_number:)
      fail!("invoice is required", provider) if blank?(value)

      reference = if value.is_a?(String)
                    InvoiceReference.new(number: value)
                  else
                    build_invoice_reference(hash!(value, "invoice", provider), provider)
                  end
      fail!("invoice.number is required", provider) if need_number && blank?(reference.number)
      reference
    end

    def build_invoice_reference(h, provider)
      ubn = blank?(h[:buyer_ubn]) ? nil : h[:buyer_ubn].to_s
      fail!("invoice.buyer_ubn must be 8 digits, got #{ubn.inspect}", provider) if ubn && !ubn.match?(UBN_FORMAT)

      InvoiceReference.new(
        number: presence(h[:number]),
        invoice_datetime: h[:invoice_datetime] &&
          Taipei.time(h[:invoice_datetime], field: "invoice.invoice_datetime", provider: provider),
        random_code: presence(h[:random_code]),
        order_id: presence(h[:order_id]),
        total_amount: h[:total_amount] && Number.integer!(h[:total_amount], field: "invoice.total_amount",
                                                                             provider: provider),
        buyer_ubn: ubn,
        tax_type: h[:tax_type] && enum!(h[:tax_type], REFERENCE_TAX_TYPES, :"invoice.tax_type", provider),
        tax_rate: h[:tax_rate].nil? ? nil : mig_rate!(h[:tax_rate], "invoice.tax_rate", provider)
      )
    end

    # An AllowanceReference, a Hash of its fields, or a plain allowance number.
    def allowance_reference!(value, provider)
      fail!("allowance is required", provider) if blank?(value)
      return AllowanceReference.new(allowance_number: value) if value.is_a?(String)

      h = hash!(value, "allowance", provider)
      AllowanceReference.new(
        allowance_number: fetch!(h, :allowance_number, provider),
        allowance_date: h[:allowance_date] &&
          Taipei.date(h[:allowance_date], field: "allowance.allowance_date", provider: provider),
        invoice_number: presence(h[:invoice_number])
      )
    end

    def presence(value)
      blank?(value) ? nil : value
    end

    # --- builders --------------------------------------------------------------

    def build_buyer(value, provider)
      return nil if value.nil?

      h = hash!(value, "buyer", provider)
      ubn = blank?(h[:ubn]) ? nil : h[:ubn].to_s
      fail!("buyer ubn must be 8 digits, got #{ubn.inspect}", provider) if ubn && !ubn.match?(UBN_FORMAT)

      Buyer.new(name: length!(h[:name], :buyer_name, provider), ubn: ubn,
                email: length!(h[:email], :buyer_email, provider),
                address: length!(h[:address], :buyer_address, provider),
                phone: length!(h[:phone], :buyer_phone, provider))
    end

    def build_carrier(value, provider)
      return nil if value.nil?

      h = hash!(value, "carrier", provider)
      type = enum!(h[:type], CarrierType::ALL, :carrier_type, provider)
      format = CARRIER_FORMATS[type]
      if format && !h[:code].to_s.match?(format)
        fail!("carrier code for #{type} must match #{format.source}, got #{h[:code].inspect}", provider)
      end
      # MIG 表 15-3: no space, half-width or full-width, at either end.
      if h[:code].to_s.match?(/\A[\s\u3000]|[\s\u3000]\z/)
        fail!("carrier code must not start or end with a space, got #{h[:code].inspect}", provider)
      end
      Carrier.new(type: type, code: length!(h[:code], :carrier_code, provider))
    end

    def build_donation(value, provider)
      return nil if value.nil?

      # Kept as a String: a 愛心碼 is an identifier, not a number, and real ones
      # carry a leading zero (0096) that an integer round-trip would destroy.
      npoban = fetch!(hash!(value, "donation", provider), :npoban, provider).to_s
      unless npoban.match?(Donation::CODE_FORMAT)
        fail!("npoban must be 3–7 digits (愛心碼), got #{npoban.inspect}", provider)
      end

      Donation.new(npoban: npoban)
    end

    # nil when the caller gives no amount: the core derives it from the items.
    def build_amount(value, provider)
      return nil if value.nil?

      h = hash!(value, "amount", provider)
      sales, tax, total = %i[sales_amount tax_amount total_amount].map do |field|
        value = Number.integer!(h[field], field: "amount.#{field}", provider: provider)
        fail!("amount.#{field} must not be negative, got #{value}", provider) if value.negative?
        value
      end
      unless sales + tax == total
        fail!("amount total #{total} != sales #{sales} + tax #{tax}", provider)
      end
      AmountSummary.new(sales_amount: sales, tax_amount: tax, total_amount: total)
    end

    def build_items(value, provider)
      fail!("items must be a non-empty array", provider) unless value.is_a?(Array) && !value.empty?

      value.each_with_index.map do |item, index|
        h = hash!(item, "items[#{index}]", provider)
        %i[quantity unit_price amount].each do |field|
          Number.decimal!(fetch!(h, field, provider), field: "items[#{index}].#{field}", provider: provider)
        end
        InvoiceItem.new(
          description: length!(fetch!(h, :description, provider), :item_description, provider),
          quantity: fetch!(h, :quantity, provider),
          unit_price: fetch!(h, :unit_price, provider),
          amount: fetch!(h, :amount, provider),
          unit: length!(h[:unit], :item_unit, provider),
          tax_type: h[:tax_type] && enum!(h[:tax_type], TaxType::ALL, :tax_type, provider),
          remark: length!(h[:remark], :item_remark, provider)
        )
      end
    end

    # --- checks ----------------------------------------------------------------

    # Only an allowance can have a MIXED tax type, from the reference of a
    # mixed-tax invoice. MIXED is not a type of a line, so each item then needs
    # its own.
    def check_item_tax_types!(items, tax_type, provider)
      return unless tax_type == TaxType::MIXED

      index = items.index { |item| item.tax_type.nil? }
      fail!("items[#{index}].tax_type is required when the invoice has mixed tax", provider) if index
    end

    # G0401 wants each item amount without tax in whole TWD [mig 表 18-5]. A
    # line tax is whole TWD too, so the amount the caller gives has to be whole,
    # with or without tax. Quantity and unit price may still have decimals.
    def check_whole_amounts!(items, provider)
      items.each_with_index do |item, index|
        next if Number.decimal!(item.amount, field: "items[#{index}].amount", provider: provider).denominator == 1

        fail!("items[#{index}].amount must be a whole number on an allowance (MIG G0401), got #{item.amount}",
              provider)
      end
    end

    # MIG 4.1 does not allow a negative amount on an allowance. An invoice may
    # have a negative discount line, so build_items does not check this.
    def check_not_negative!(items, provider)
      items.each_with_index do |item, index|
        %i[amount quantity unit_price].each do |field|
          value = Number.decimal!(item.public_send(field), field: "items[#{index}].#{field}", provider: provider)
          fail!("items[#{index}].#{field} must not be negative, got #{item.public_send(field)}", provider) if
            value.negative?
        end
      end
    end

    # A B2B invoice needs a 統一編號. An explicit category has to agree with it.
    # The value as it is, after a check against its MIG length.
    def length!(value, field, provider)
      limit = MIG_LENGTHS.fetch(field)
      length = value.to_s.length
      fail!("#{field} must be #{limit} characters or fewer (MIG), got #{length}", provider) if length > limit
      value
    end

    def check_consumer_name!(category, buyer, provider)
      return if buyer.nil? || buyer.business? || category == InvoiceCategory::B2B
      return unless buyer.name.to_s.match?(ZERO_NAME)

      fail!("a consumer's buyer name must not be #{buyer.name.inspect} (MIG)", provider)
    end

    def check_category!(category, buyer, provider)
      business = buyer&.business? || false
      if category == InvoiceCategory::B2B && !business
        fail!("a B2B invoice needs buyer.ubn", provider)
      elsif category == InvoiceCategory::B2C && business
        fail!("a B2C invoice cannot carry buyer.ubn #{buyer.ubn}", provider)
      end
    end

    # A decimal rate that the MIG allows. When none is given, the lines decide,
    # not the header: a taxable line is taxed at 5% under a tax-free header
    # too. A special-tax line has no default: the caller has to give its rate.
    def tax_rate!(value, items, tax_type, provider)
      return mig_rate!(value, "tax_rate", provider) unless value.nil?

      types = items.map { |item| item.tax_type || tax_type }
      return nil if types.include?(TaxType::SPECIAL)

      types.include?(TaxType::TAXABLE) ? STANDARD_TAX_RATE : 0r
    end

    # A taxed line needs a rate above 0. At rate 0 it would file taxable sales
    # as untaxed. A taxable line takes the general rate only. Lines that are
    # not taxed do not use the rate.
    def check_tax_rate!(rate, items, tax_type, provider)
      types = items.map { |item| item.tax_type || tax_type }
      taxed = types.find { |type| TaxType::TAXED.include?(type) }
      return if taxed.nil?

      fail!("tax_rate is required for a #{taxed} line", provider) if rate.nil?
      fail!("tax_rate must be above 0 when a line is taxable", provider) if rate.zero?
      return unless types.include?(TaxType::TAXABLE) && !TAXABLE_RATES.include?(rate)

      fail!("a taxable line takes the general rate #{TAXABLE_RATES.map { |r| Number.plain(r) }.join(', ')}, " \
            "got #{Number.plain(rate)}. The other rates are for special tax", provider)
    end

    def mig_rate!(value, field, provider)
      rate = Number.decimal!(value, field: field, provider: provider)
      unless TAX_RATES.include?(rate)
        fail!("#{field} must be one of the MIG rates (0, 0.01, 0.02, 0.05, 0.15, 0.25), got #{value.inspect}",
              provider)
      end
      rate
    end

    # A MIG code given as a String or an Integer. nil when it is not given.
    def code!(value, codes, field, provider)
      return nil if blank?(value)

      code = value.to_s
      fail!("#{field} must be one of #{codes.join(', ')}, got #{value.inspect}", provider) unless codes.include?(code)
      code
    end

    # The MIG requires CustomsClearanceMark and ZeroTaxRateReason on a
    # zero-rated invoice [mig 表 15-3]. ECPay can take the reason from its back
    # office, but the reason goes to the MOF in the end, so the caller gives it.
    def check_zero_rated!(parsed, provider)
      return unless parsed.zero_rated?

      if parsed.customs_clearance_mark.nil?
        fail!("a zero-rated invoice needs customs_clearance_mark (1 or 2)", provider)
      end
      return unless parsed.zero_tax_rate_reason.nil?

      fail!("a zero-rated invoice needs zero_tax_rate_reason (71 to 79)", provider)
    end

    def reason!(reason, provider)
      length = reason.to_s.length
      fail!("reason must be #{MAX_REASON_LENGTH} characters or fewer, got #{length}", provider) if length > MAX_REASON_LENGTH
      reason
    end

    # --- helpers ---------------------------------------------------------------

    def enum!(value, allowed, field, provider)
      return value if allowed.include?(value)

      symbol = value.is_a?(String) ? value.downcase.to_sym : nil
      return symbol if symbol && allowed.include?(symbol)

      fail!("invalid #{field}: #{value.inspect}", provider)
    end

    # Read a required field, or fail naming it. "Required" means present, not
    # merely non-nil: an empty string is a missing value everywhere in this
    # model, and letting one through only defers the failure to the provider.
    def fetch!(hash, key, provider)
      value = hash[key]
      fail!("#{key} is required", provider) if blank?(value)
      value
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    def fail!(message, provider)
      raise ValidationError.new(message, provider: provider || "einvoice")
    end

    # Coerce a value that has to be an object, naming the field it came from.
    # Every nested shape goes through here, so a caller who passes a String, an
    # Array or nothing at all gets the same {ValidationError} as any other bad
    # input instead of a NoMethodError raised three frames deeper.
    def hash!(value, field, provider)
      fail!("#{field} must be an object, got #{type_of(value)}", provider) unless value.is_a?(Hash)

      symbolize_keys(value)
    end

    # One level deep, which is all the nesting there is: arrays of hashes are
    # handled by the per-item builders, which call back through {hash!}.
    def symbolize_keys(hash)
      hash.each_with_object({}) { |(key, value), out| out[key.to_sym] = value }
    end

    def type_of(value)
      value.nil? ? "nil" : value.class.name
    end
  end
end
