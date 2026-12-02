# frozen_string_literal: true

require "net/http"
require "uri"
require "json"

module Einvoice
  module ECPay
    # Speaks the ECPay B2C wire protocol: wrap a payload Hash as
    # <tt>{ MerchantID, RqHeader: { Timestamp, Revision }, Data: <encrypted> }</tt>,
    # POST it as JSON, then unwrap and check both result layers, raising the
    # matching {Einvoice::Error} subclass.
    #
    # Callers get the decrypted business payload back and never see the envelope.
    class Client
      PROVIDER = "ecpay"

      # B2C 電子發票 hosts.
      BASE_URL = {
        test: "https://einvoice-stage.ecpay.com.tw",
        production: "https://einvoice.ecpay.com.tw"
      }.freeze

      # Sent in every RqHeader. The current B2C docs do not list Revision. Stage
      # takes any value, or none, and sends it back (checked by hand on
      # 2026-11-27). It stays until docs/providers/ecpay/b2c.md, open question 1,
      # is settled.
      REVISION = "3.0.0"

      attr_reader :merchant_id, :mode, :base_url, :timeout

      def initialize(merchant_id:, hash_key:, hash_iv:, mode: ProviderMode::TEST,
                     base_url: nil, timeout: 30)
        @merchant_id = merchant_id.to_s
        @hash_key = hash_key.to_s
        @hash_iv = hash_iv.to_s
        @mode = mode
        @base_url = Redaction.base_url!(base_url || BASE_URL.fetch(mode) do
          raise ValidationError.new("Unknown ECPay mode: #{mode.inspect}", provider: PROVIDER)
        end, provider: PROVIDER)
        @timeout = timeout
      end

      # The HashKey and HashIV stay out of logs and consoles.
      def inspect
        "#<#{self.class.name} merchant_id=#{@merchant_id.inspect} mode=#{@mode.inspect} " \
          "base_url=#{@base_url.inspect} hash_key=#{Redaction::FILTERED} hash_iv=#{Redaction::FILTERED}>"
      end
      alias to_s inspect

      # POST +data+ to +path+ and return the decrypted business payload.
      #
      # @param success_codes [Array<Integer>] extra +RtnCode+s to accept besides +1+
      # @param plain_data [Boolean] the endpoint answers with unencrypted +Data+
      def request(path, data, success_codes: [], plain_data: false)
        envelope = post(path, build_body(data))
        check_transport!(envelope)

        result = plain_data ? envelope["Data"] : decrypt_data(envelope["Data"])
        check_business!(result, success_codes)
        result
      end

      private

      def build_body(data)
        {
          "MerchantID" => @merchant_id,
          "RqHeader" => { "Timestamp" => Time.now.to_i, "Revision" => REVISION },
          # MerchantID is required in the encrypted payload as well as the envelope.
          "Data" => Crypto.encrypt_data(
            { "MerchantID" => @merchant_id }.merge(stringify(data)), @hash_key, @hash_iv
          )
        }
      end

      # Omit nils rather than sending JSON nulls: an absent optional field is the
      # shape ECPay's own SDKs produce, and the shape these endpoints were verified
      # against. Top-level only — nested payloads are built without nils.
      def stringify(data)
        data.each_with_object({}) do |(key, value), out|
          out[key.to_s] = value unless value.nil?
        end
      end

      def post(path, body)
        uri = URI("#{@base_url}#{path}")
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = @timeout
        http.read_timeout = @timeout

        response = nil
        http.request(post_request(uri, body)) { |res| (response = res).read_body }
        check_rate_limit!(response)
        parse_json(response)
      rescue *Error::NETWORK_ERRORS => e
        raise NetworkError.for_failure(e, provider: PROVIDER, name: "ECPay", response: response)
      end

      # ECPay answers HTTP 403 when a merchant calls too often, and asks it to wait
      # 30 minutes. The caller can retry later.
      def check_rate_limit!(response)
        return unless response.code.to_i == 403

        raise NetworkError.new("ECPay returned HTTP 403: too many calls, wait 30 minutes",
                               provider: PROVIDER, reason: Reason::RATE_LIMITED, raw_code: response.code)
      end

      def post_request(uri, body)
        request = Net::HTTP::Post.new(uri.request_uri)
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(body)
        request
      end

      # ECPay answers some errors with HTTP 500 and a normal envelope (a wrong
      # HashKey gives TransCode 110), so the body decides when it can be read.
      # Only a body that is not JSON falls back to the HTTP status.
      # A body that ECPay wrote (a JSON object with +TransCode+) decides the
      # error, whatever the HTTP status. Any other body falls back to the
      # status: HTTP 429 and 5xx are a NetworkError, such as a gateway's own
      # JSON error page (docs/providers/README.md, "The unified model").
      def parse_json(response)
        body = JSON.parse(response.body.to_s)
        unless body.is_a?(Hash) && body.key?("TransCode")
          status_error = NetworkError.for_status(response, provider: PROVIDER)
          raise status_error if status_error
        end
        body
      rescue JSON::ParserError => e
        status_error = NetworkError.for_status(response, provider: PROVIDER)
        raise status_error if status_error

        raise ProviderError.new(
          "ECPay returned a non-JSON response (HTTP #{response.code})",
          provider: PROVIDER, raw_code: response.code, cause: e
        )
      end

      # Layer 1 — the envelope. A failure here means the request never reached the
      # business logic (bad credentials, skewed clock, malformed encryption).
      def check_transport!(envelope)
        trans_code = envelope["TransCode"]
        return if trans_code.to_i == 1 && !blank?(envelope["Data"])

        code, reason = Errors.classify_transport(trans_code)
        message = envelope["TransMsg"].to_s
        raise Einvoice::Error.for(
          code, message.empty? ? "ECPay transport error" : message,
          provider: PROVIDER, reason: reason, raw_code: trans_code.to_s,
          raw_message: message, raw: envelope
        )
      end

      # Layer 2 — the business result, only reachable once the envelope was good.
      def check_business!(result, success_codes)
        unless result.is_a?(Hash)
          raise ProviderError.new("ECPay returned an unexpected Data payload", provider: PROVIDER,
                                                                              raw: result)
        end

        rtn_code = result["RtnCode"].to_i
        return if rtn_code == 1 || success_codes.include?(rtn_code)

        message = result["RtnMsg"].to_s
        code, reason = Errors.classify(rtn_code, message)
        raise Einvoice::Error.for(
          code, message.empty? ? "ECPay returned an error" : message,
          provider: PROVIDER, reason: reason, raw_code: rtn_code.to_s,
          raw_message: message, raw: result
        )
      end

      def decrypt_data(data)
        Crypto.decrypt_data(data, @hash_key, @hash_iv)
      end

      def blank?(value)
        value.nil? || (value.respond_to?(:empty?) && value.empty?)
      end
    end
  end
end
