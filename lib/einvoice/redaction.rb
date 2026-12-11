# frozen_string_literal: true

require "uri"

module Einvoice
  # Keeps credentials, buyer data and plain-HTTP traffic out of places where
  # they leak: inspect output (logs, consoles, error trackers) and the network.
  module Redaction
    FILTERED = "[FILTERED]"

    # For value types with a +raw+ field. +raw+ is the provider's response, and
    # it holds the buyer's name, address, email and phone, so inspect and pp
    # show it as [FILTERED]. Read +#raw+ directly when you need it.
    module Raw
      def inspect
        fields = to_h.map do |key, value|
          shown = key == :raw || (key == :buyer_name && !value.nil?) ? FILTERED : value.inspect
          "#{key}=#{shown}"
        end
        "#<data #{self.class.name} #{fields.join(', ')}>"
      end
      alias to_s inspect

      def pretty_print(printer)
        printer.text(inspect)
      end
    end

    LOCALHOST = %w[localhost 127.0.0.1 ::1 [::1]].freeze

    module_function

    # A base URL for a provider. It has to use https. Only localhost may use
    # http, for tests. Credentials and buyer data must not go over plain HTTP.
    # It must not carry userinfo either, because Client#inspect prints the base URL.
    # A query or a fragment is refused: a client appends its path, so
    # +https://host/gw?a=1+ would send +/gw?a=1/path+ to the wrong place.
    #
    # Returns the URL without a trailing slash, frozen, so a client can append
    # a path and nobody can change it after the checks.
    def base_url!(url, provider:)
      uri = URI.parse(url.to_s)
      raise ValidationError.new("base_url must not contain a user or password", provider: provider) if uri.userinfo
      if uri.query || uri.fragment
        raise ValidationError.new("base_url must not contain a query or a fragment", provider: provider)
      end
      return url.to_s.chomp("/").freeze if uri.scheme == "https" && !uri.host.to_s.empty?
      return url.to_s.chomp("/").freeze if uri.scheme == "http" && LOCALHOST.include?(uri.host)

      raise ValidationError.new("base_url must use https (http is allowed for localhost only), got #{url}",
                                provider: provider)
    rescue URI::InvalidURIError
      # Not the URL itself: a malformed one may still hold a password.
      raise ValidationError.new("base_url is not a valid URL", provider: provider)
    end
  end
end
