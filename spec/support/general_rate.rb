# frozen_string_literal: true

# A future case, not the real one. The general tax rate (一般稅額) is 5%
# today, and no change of it has been announced. The law allows 5% to 10%
# (營業稅法第 10 條), so the rate may change one day. This helper acts as if
# the MIG and the core already took a new rate, such as 8%. A provider that
# still has 5% only must refuse it. So each adapter keeps its own rate check,
# and the specs that call this helper show why. The stub ends with the example.
module GeneralRateHelper
  def general_rate_becomes(rate)
    stub_const("Einvoice::Input::TAX_RATES", Einvoice::Input::TAX_RATES + [rate])
    stub_const("Einvoice::Input::TAXABLE_RATES", Einvoice::Input::TAXABLE_RATES + [rate])
  end
end

RSpec.configure { |config| config.include GeneralRateHelper }
