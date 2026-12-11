# frozen_string_literal: true

require "set"

module Einvoice
  module Amego
    # {Einvoice::Provider} over Amego 光貿's JSON API, with 自動配號: Amego picks
    # the invoice number.
    #
    # docs/providers/amego/api.md describes the API and the choices below.
    #
    # Two behaviours to know:
    #
    # - A void is queued. Amego accepts it at once, but a query right after it
    #   can still report the invoice as issued.
    # - An allowance needs the original invoice's buyer and date. The reference
    #   from {#issue} or {#query} carries +invoice_datetime+, +buyer_ubn+ and
    #   +buyer_name+, so the adapter skips +invoice_query+. When +buyer_name+ or
    #   +invoice_datetime+ is missing, it queries the invoice (falling back to
    #   +invoice_list+ for the invoice date on code 51 past 180 days), unless
    #   +provider_options+ gives +buyer_name+ and the reference has the date.
    class Provider < ::Einvoice::Provider
      CAPABILITIES = Set[
        Capability::ISSUE,
        Capability::VOID,
        Capability::ALLOWANCE,
        Capability::VOID_ALLOWANCE,
        Capability::QUERY,
        Capability::QUERY_BY_ORDER_ID,
        Capability::B2B,
        Capability::MIXED_TAX,
        Capability::CARRIER_VALIDATION
      ].freeze

      # The barcode code for a mobile barcode that is not registered.
      UNREGISTERED_BARCODE = "9000113"
      PAST_DEADLINE_CODE = "51"
      INVOICE_LIST_LIMIT = 500

      VOID_TYPES = %w[C0501 A0501 A0201 A0202].freeze
      ISSUE_TYPES = %w[C0401 A0401 A0101 A0102].freeze
      LIVE_ALLOWANCE_TYPES = %w[D0401 G0401 B0401 B0101 B0102].freeze

      attr_reader :capabilities, :client

      def initialize(ban:, app_key:, mode: ProviderMode::TEST, base_url: nil, timeout: 30, clock: -> { Time.now })
        super()
        @client = Client.new(ban: ban, app_key: app_key, mode: mode, base_url: base_url, timeout: timeout,
                             clock: clock)
        @clock = clock
        @capabilities = CAPABILITIES
      end

      def name
        Client::PROVIDER
      end

      # Fetch Amego's server clock as a Taipei (+08:00) {Time}.
      def server_time
        @client.server_time
      end

      # Remaining auto-assigned (自動配號) invoice numbers for +date+'s
      # bimonthly period. Counts active (+status: 1+) +category: 1+ leaves in
      # +/json/track_all+ matching +track_api_code+ (default +""+, the empty-code
      # pool; pass your issue +track_api_code+ when using coded tracks).
      def remaining_numbers(date: Taipei.date(@clock.call), track_api_code: "")
        target_date = Taipei.date(date, field: "date", provider: name)
        period = (target_date.month - 1) / 2
        result = @client.request("/json/track_all", { "Year" => target_date.year, "Period" => period })
        pool = track_api_code.to_s
        track_leaves(result["data"]).sum do |leaf|
          next 0 unless leaf["category"].to_i == 1 && leaf["status"].to_i == 1 && leaf["TrackApiCode"].to_s == pool

          leaf_remaining(leaf)
        end
      end

      # Call any Amego path with an optional raw payload, for example
      #
      #   provider.raw("/json/barcode", { barCode: "/ABC1234" })
      #   provider.raw("/json/lottery_type")
      #
      # The signing and the error mapping are applied as usual. Brace the Hash:
      # an unbraced one is read as keyword arguments.
      def raw(path, payload = nil)
        @client.request(path, payload)
      end

      # 開立發票 (+f0401+).
      def issue(input)
        parsed = Input.issue(input, provider: name)
        assert_currency_supported!(parsed.currency)
        data = Payload.issue(parsed)
        result = @client.request("/json/f0401", data)

        IssueInvoiceResult.new(
          invoice_number: result["invoice_number"].to_s,
          invoice_datetime: unix_time(result["invoice_time"]),
          random_code: result["random_number"].to_s,
          order_id: parsed.order_id,
          total_amount: parsed.amount.total_amount,
          buyer_ubn: parsed.buyer&.ubn,
          buyer_name: data["BuyerName"],
          tax_type: parsed.resolved_tax_type,
          tax_rate: parsed.tax_rate,
          status: InvoiceStatus::ISSUED,
          raw: result
        )
      end

      # 作廢發票 (+f0501+). The void is queued: see the class comment.
      def void(input)
        parsed = Input.void(input, provider: name)
        result = @client.request("/json/f0501", Payload.void(parsed))
        VoidInvoiceResult.new(invoice_number: parsed.invoice.number, status: InvoiceStatus::VOIDED, raw: result)
      end

      # 開立折讓 (+g0401+). The seller assigns the allowance number, so the
      # result's +allowance_number+ is the input's +allowance_id+. The allowance
      # date is today in Taipei.
      def allowance(input)
        parsed = Input.allowance(input, provider: name)
        allowance_date = Taipei.date(@clock.call)
        data = Payload.allowance(parsed, original_invoice(parsed), allowance_date)
        result = @client.request("/json/g0401", data)

        AllowanceResult.new(
          allowance_number: parsed.allowance_id.to_s,
          invoice_number: parsed.invoice.number,
          allowance_date: allowance_date,
          total_amount: parsed.amount.total_amount,
          raw: result
        )
      end

      # 作廢折讓 (+g0501+). Amego takes no reason here.
      def void_allowance(input)
        parsed = Input.void_allowance(input, provider: name)
        result = @client.request("/json/g0501", Payload.void_allowance(parsed))
        VoidAllowanceResult.new(allowance_number: parsed.allowance.allowance_number, raw: result)
      end

      # 查詢發票 (+invoice_query+), by order id when the reference has one, else
      # by invoice number. Within 180 days of the invoice.
      def query(input)
        reference = Input.query(input, provider: name).invoice
        assert_supports!(Capability::QUERY_BY_ORDER_ID) if reference.order_id
        build_query_result(fetch_invoice(Payload.query(reference)))
      end

      # Whether a carrier is registered (+barcode+). Amego can check a 手機條碼
      # only. For a donation code, use {Einvoice::MOF::DonationCodes}.
      def validate_carrier(carrier)
        parsed = Input.carrier(carrier, provider: name)
        unless parsed.type == CarrierType::MOBILE_BARCODE
          raise UnsupportedError.new("Amego can check a mobile barcode only, not #{parsed.type}", provider: name)
        end

        begin
          @client.request("/json/barcode", { "barCode" => parsed.code })
        rescue Error => e
          return false if e.raw_code == UNREGISTERED_BARCODE

          raise
        end
        true
      end

      private

      def fetch_invoice(payload)
        data = @client.request("/json/invoice_query", payload)["data"]
        return data if data.is_a?(Hash)

        raise ProviderError.new("Amego returned no invoice data", provider: name, raw: data)
      end

      # The original invoice's buyer and date (docs, section 4.1). The reference
      # from {#issue} or {#query} carries the date, 統一編號 and buyer name. When
      # +buyer_name+ (or +invoice_datetime+) is missing and +provider_options+
      # does not supply +buyer_name+, the adapter queries +invoice_query+ (falling
      # back to +invoice_list+ on code 51 past 180 days). A failed lookup is the
      # provider's error, not the invoice's: a NotFoundError would read as "the
      # invoice of this call does not exist".
      def original_invoice(parsed)
        reference = parsed.invoice
        buyer_name = presence(Payload.string_keys(parsed.provider_options)["buyer_name"]) || reference.buyer_name
        if buyer_name && reference.invoice_datetime
          return { buyer_identifier: reference.buyer_ubn || Payload::CONSUMER_ID, buyer_name: buyer_name,
                   invoice_datetime: reference.invoice_datetime }
        end

        found = lookup(reference)
        invoice_datetime = reference.invoice_datetime || found[:invoice_datetime]
        if invoice_datetime.nil?
          raise ProviderError.new("allowance needs the invoice date; the invoice found by number has none",
                                  provider: name, reason: Reason::LOOKUP_FAILED)
        end
        { buyer_identifier: reference.buyer_ubn || found[:buyer_ubn] || Payload::CONSUMER_ID,
          buyer_name: buyer_name || found[:buyer_name].to_s,
          invoice_datetime: invoice_datetime }
      end

      def lookup(reference)
        found = build_query_result(fetch_invoice(Payload.query(InvoiceReference.new(number: reference.number))))
        { buyer_ubn: found.buyer.ubn, buyer_name: found.buyer.name, invoice_datetime: found.invoice_datetime }
      rescue Error => e
        return lookup_in_list(reference.number, reference.invoice_datetime) if
          e.raw_code == PAST_DEADLINE_CODE && reference.invoice_datetime

        raise lookup_error(e)
      end

      def lookup_in_list(number, invoice_datetime)
        date = Payload.ymd(invoice_datetime)
        page = 1
        loop do
          response = fetch_invoice_list(date, page)
          entries = Array(response["data"])
          match = entries.find { |row| row.is_a?(Hash) && row["invoice_number"].to_s == number }
          if match
            buyer = build_buyer(match)
            return { buyer_ubn: buyer.ubn, buyer_name: buyer.name,
                     invoice_datetime: taipei_time(match["invoice_date"], match["invoice_time"]) || invoice_datetime }
          end
          break if entries.empty? || page >= response["page_total"].to_i

          page += 1
        end

        raise ProviderError.new("allowance needs the invoice's buyer and date; #{number} was not found on #{date}",
                                provider: name, reason: Reason::LOOKUP_FAILED)
      end

      def fetch_invoice_list(date, page)
        @client.request("/json/invoice_list", {
                          "date_select" => 1, "date_start" => date, "date_end" => date,
                          "limit" => INVOICE_LIST_LIMIT, "page" => page
                        })
      rescue Error => e
        raise lookup_error(e)
      end

      def lookup_error(error)
        ProviderError.new("allowance needs the invoice's buyer and date; looking them up failed: #{error.message}",
                          provider: name, reason: Reason::LOOKUP_FAILED, cause: error)
      end

      # invoice_query sends both totals for B2C and B2B [live], so a missing one
      # is an error. So is a value that is not a whole number.
      def build_query_result(data)
        tax = Number.response_integer!(data["tax_amount"], field: "tax_amount", provider: name, raw: data)
        total = Number.response_integer!(data["total_amount"], field: "total_amount", provider: name, raw: data)
        tax_type = INVOICE_TAX_TYPE[data["tax_type"].to_s]
        items = TaxType.fill_items(Array(data["product_item"]).map { |row| build_item(row) }, tax_type)
        QueryInvoiceResult.new(
          invoice_number: data["invoice_number"].to_s,
          invoice_datetime: taipei_time(data["invoice_date"], data["invoice_time"]),
          random_code: data["random_number"].to_s,
          order_id: presence(data["order_id"]),
          status: status_of(data),
          amount: AmountSummary.new(sales_amount: total - tax, tax_amount: tax, total_amount: total),
          buyer: build_buyer(data),
          items: items,
          tax_type: tax_type,
          tax_rate: query_rate(data["tax_rate"]),
          raw: data
        )
      end

      # invoice_query +tax_type+ → unified 課稅別. 9 is mixed.
      INVOICE_TAX_TYPE = Payload::TAX_TYPE.invert.merge(Payload::MIXED_TAX_CODE => TaxType::MIXED).freeze

      # A rate that is not a MIG rate reads as nil, so an allowance has to give
      # one.
      def query_rate(reported)
        Input.mig_rate!(reported, "tax_rate", name)
      rescue ValidationError
        nil
      end

      # docs, section 4.4. A cancelled (+C0701+) or rejected (+A0301+, +A0302+)
      # invoice has no unified status, so it is nil. The raw type stays in
      # +raw["invoice_type"]+.
      def status_of(data)
        type = data["invoice_type"].to_s
        return InvoiceStatus::VOIDED if VOID_TYPES.include?(type)
        return nil unless ISSUE_TYPES.include?(type)

        live = Array(data["allowance"]).any? { |row| LIVE_ALLOWANCE_TYPES.include?(row["invoice_type"].to_s) }
        live ? InvoiceStatus::ALLOWANCE : InvoiceStatus::ISSUED
      end

      def build_buyer(data)
        id = data["buyer_identifier"].to_s
        Buyer.new(name: presence(data["buyer_name"]),
                  ubn: id.empty? || id == Payload::CONSUMER_ID ? nil : id,
                  email: presence(data["buyer_email_address"]),
                  address: presence(data["buyer_address"]),
                  phone: presence(data["buyer_telephone_number"]))
      end

      def build_item(row)
        InvoiceItem.new(
          description: row["description"].to_s,
          quantity: item_number(row, "quantity"),
          unit_price: item_number(row, "unit_price"),
          amount: item_number(row, "amount"),
          unit: presence(row["unit"]),
          tax_type: Payload::TAX_TYPE.invert[row["tax_type"].to_s],
          remark: presence(row["remark"])
        )
      end

      # A missing item number is nil, not 0.
      def item_number(row, field)
        Number.response_plain(row[field], field: "product_item #{field}", provider: name, raw: row)
      end

      def presence(value)
        string = value.to_s
        string.empty? ? nil : string
      end

      def unix_time(value)
        seconds = Integer(value.to_s, exception: false)
        seconds && Time.at(seconds).getlocal("+08:00")
      end

      # "20221201" and "09:56:38" (UTC+8) → Time, or nil without a date.
      def taipei_time(date, time)
        match = /\A(\d{4})(\d{2})(\d{2})\z/.match(date.to_s)
        return nil unless match

        hour, minute, second = time.to_s.split(":").map(&:to_i)
        Time.new(*match.captures.map(&:to_i), hour.to_i, minute.to_i, second.to_i, "+08:00")
      end

      def track_leaves(nodes)
        Array(nodes).flat_map do |node|
          next [] unless node.is_a?(Hash)

          node["layer"].to_i == 3 ? [node] : track_leaves(node["data"])
        end
      end

      def leaf_remaining(leaf)
        start_num = Integer(leaf["start"].to_s, 10, exception: false)
        end_num = Integer(leaf["end"].to_s, 10, exception: false)
        if start_num.nil? || end_num.nil? || end_num < start_num
          raise ProviderError.new("Amego returned an invalid track range", provider: name, raw: leaf)
        end

        now_str = leaf["now"].to_s
        return end_num - start_num + 1 if now_str.empty?

        # +now+ is the last number issued, so start - 1 (none yet) to end.
        now_num = Integer(now_str, 10, exception: false)
        if now_num.nil? || now_num < start_num - 1 || now_num > end_num
          raise ProviderError.new("Amego returned an invalid track position", provider: name, raw: leaf)
        end

        end_num - now_num
      end
    end
  end
end
