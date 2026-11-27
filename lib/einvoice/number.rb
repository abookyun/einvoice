# frozen_string_literal: true

module Einvoice
  # Number checks for MIG fields. Amounts on an item may have up to 7 decimal
  # places (MIG 表 15-5). Totals are whole TWD.
  module Number
    DECIMAL_PLACES = 7
    DECIMAL = /\A-?\d+(\.\d+)?\z/
    # The default of +if_missing+: the value is required.
    REQUIRED = Object.new.freeze
    private_constant :REQUIRED

    module_function

    # A Rational for a number with at most 7 decimal places. Accepts Integer,
    # Rational, BigDecimal, Float and numeric strings. Float goes through its
    # string form, so 0.1 stays 1/10 and does not become a binary fraction.
    def decimal!(value, field:, provider: nil)
      rational = to_rational(value)
      invalid!("#{field} must be a number, got #{value.inspect}", provider) if rational.nil?
      if (rational * (10**DECIMAL_PLACES)).denominator != 1
        invalid!("#{field} may have at most #{DECIMAL_PLACES} decimal places, got #{value.inspect}", provider)
      end
      rational
    end

    def integer!(value, field:, provider: nil)
      rational = to_rational(value)
      if rational.nil? || rational.denominator != 1
        invalid!("#{field} must be a whole number, got #{value.inspect}", provider)
      end
      rational.to_i
    end

    def to_rational(value)
      case value
      when Integer, Rational then value.to_r
      when Float then value.finite? ? Rational(value.to_s) : nil
      when Numeric then value.to_r
      when String then value.strip.match?(DECIMAL) ? Rational(value.strip) : nil
      end
    end

    # An Integer when the value is whole, else a Float, so an amount serializes
    # as 95 or 47.5 and not as a Rational.
    def plain(value)
      value.denominator == 1 ? value.to_i : value.to_f
    end

    # --- provider responses ----------------------------------------------------
    #
    # A number in a provider's response goes through the same parser as the
    # input. It is the provider's data, not the caller's, so a value that is not
    # a number raises ProviderError, with the response in +raw+. Nothing reads
    # such a value as 0, and nothing cuts off its decimals.

    # A Rational, or nil when the provider sent no value.
    def response(value, field:, provider:, raw:)
      return nil if value.nil? || (value.is_a?(String) && value.strip.empty?)

      rational = to_rational(value)
      return rational unless rational.nil?

      raise ProviderError.new("the #{provider} response has a #{field} that is not a number: #{value.inspect}",
                              provider: provider, raw: raw)
    end

    # #response as an Integer or a Float (#plain), or nil when it is missing.
    # For the numbers of an item, which may have decimals.
    def response_plain(value, field:, provider:, raw:)
      rational = response(value, field: field, provider: provider, raw: raw)
      rational && plain(rational)
    end

    # A whole number, such as a total. The provider has to send it, unless
    # +if_missing+ gives the value to use when it does not. Use that only for a
    # field that no live response shows, and say why where it is used.
    def response_integer!(value, field:, provider:, raw:, if_missing: REQUIRED)
      rational = response(value, field: field, provider: provider, raw: raw)
      return if_missing if rational.nil? && !REQUIRED.equal?(if_missing)
      return rational.to_i if rational&.denominator == 1

      problem = rational.nil? ? "has no #{field}" : "has a #{field} that is not a whole number: #{value.inspect}"
      raise ProviderError.new("the #{provider} response #{problem}", provider: provider, raw: raw)
    end

    def invalid!(message, provider)
      raise ValidationError.new(message, provider: provider || "einvoice")
    end
  end
end
