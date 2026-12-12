# Einvoice

English | [繁體中文](README.zh-TW.md)

[![Build Status](https://github.com/abookyun/einvoice/actions/workflows/build.yml/badge.svg)](https://github.com/abookyun/einvoice/actions/workflows/build.yml) [![codecov](https://codecov.io/github/abookyun/einvoice/graph/badge.svg?token=yxJNmXiUyp)](https://codecov.io/github/abookyun/einvoice)

A **Taiwan e-invoice SDK** that works with several providers (加值中心). Every provider follows the same 財政部 standard, MIG 4.1. Only the wire format differs: field names, signing and the envelope. So this gem defines the five operations once: issue (開立), void (作廢), allowance (折讓), void allowance (折讓作廢) and query (查詢). Your code calls `Einvoice::Provider` with the unified types, and each provider is an adapter behind it. To move to another provider, you start with a new constructor, not new business code.

The providers still differ in what they can do. Each adapter says so through its capabilities, `query_statuses` and `UnsupportedError`, so you can check a provider before you switch to it.

> **2.0 is a rewrite, and 1.x is in maintenance mode.** 1.x was a client for one provider, Tradevan, with a different API. If you depend on it, pin `~> 1.4`. It continues on the [`1-x-stable`](https://github.com/abookyun/einvoice/tree/1-x-stable) branch. 2.0 is not backward compatible. To move to 2.0, read [Upgrading from 1.x to 2.0](docs/upgrading-to-2.0.md). The [changelog](CHANGELOG.md) lists every change.

## Providers at a glance

| | ECPay 綠界 | Amego 光貿 | ezPay 簡單行動支付 | Tradevan 關貿 DEFAULTAPI |
| --- | --- | --- | --- | --- |
| Status | Checked against ECPay's public stage | Checked against Amego's public test account | Experimental: built from ezPay's manuals, not run against ezPay | Experimental: ported from the 1.x client, not run against the live API |
| B2B (`B2B`) | Yes | Yes | Yes | Yes |
| Mixed tax (`MIXED_TAX`) | Yes | Yes | B2C only | No |
| Special tax (特種稅額) | Yes | No | No | No |
| Query by order id (`QUERY_BY_ORDER_ID`) | Yes | Yes | No | No |
| Carrier validation (`CARRIER_VALIDATION`) | Mobile barcode only | Mobile barcode only | No | No |
| Foreign currency (`FOREIGN_CURRENCY`) | No | No | No | No |
| `query_statuses` | All | All | `:voided` | `:allowance` |

All four have the five operations. A "No" raises `UnsupportedError`. The [provider notes](docs/providers/README.md) compare the wire formats and the test accounts.

Other providers may follow. Most have less complete docs and no public test account, so an adapter built from docs alone stays uncertain until it runs in production.

## Installation

2.0 is in beta, and its API may still change before 2.0.0. It needs Ruby 3.3 or newer. Pin the exact version:

```ruby
gem "einvoice", "2.0.0.beta2"
```

To follow the latest work, install from `main` instead:

```ruby
gem "einvoice", git: "https://github.com/abookyun/einvoice", branch: "main"
```

From 2.0.0 on, the gem follows [Semantic Versioning](https://semver.org/), with three limits:

- The experimental adapters, ezPay and Tradevan, may change in a minor release. Nobody has run them against the provider yet, so the first real run may need a change.
- `tax_breakdown` may get new fields, or change one, in a minor release. The adapters read it, and a new provider may need more from it.
- A new check that makes the input follow the MIG is a fix, not a breaking change. An input that breaks the MIG is a wrong filing, even when a provider takes it.

`require "einvoice"` loads the core and `MockProvider` only. Require the provider you use, and only that one is loaded:

```ruby
require "einvoice/ecpay"  # or einvoice/amego, einvoice/ezpay, einvoice/tradevan
require "einvoice/mof"    # the 財政部 lookups, if you use them
```

## Usage

### Issue, query and void

Depend on the `Einvoice::Provider` contract, not on one adapter. You build each provider as an instance, and there is no global configuration. So an app with many merchants holds one provider for each set of credentials.

```ruby
# Every adapter is an Einvoice::Provider. MockProvider runs in memory.
provider = Einvoice::MockProvider.new

issued = provider.issue(
  order_id: "ORDER_1",
  buyer: { email: "buyer@example.com" },       # no ubn, so B2C (二聯式)
  items: [
    { description: "咖啡拿鐵", quantity: 1, unit_price: 100, amount: 100 }
  ],
  tax_type: "TAXABLE",
  price_mode: "TAX_INCLUSIVE",
  carrier: { type: "MEMBER" }
)

issued.invoice_number   # => "MK10000000"
issued.status           # => :issued

found = provider.query(invoice: issued.reference)
found.status            # => :issued, or nil when the provider cannot tell
provider.query_statuses # => [:issued, :voided, :allowance]

provider.void(invoice: issued.reference, reason: "客戶取消")
```

Inputs take plain hashes, with string or symbol keys. An enum field takes the symbol (`:taxable`) or a wire-style string (`"TAXABLE"`). Before anything goes over the network, the core checks the input against the MIG and turns it into immutable value objects. A bad input raises `Einvoice::ValidationError`. A value object that you build with `.new` gets the same checks. [Input rules](#input-rules) lists them.

### References

`issued.reference` is an `InvoiceReference`. It holds what a provider asks for when you later void the invoice, make an allowance on it, or query it:

- the number, `invoice_datetime`, `random_code`, `order_id`, `total_amount`, `buyer_ubn` and `buyer_name`
- `tax_type` and `tax_rate`, which an allowance takes

Store it with your order, and pass it back later:

```ruby
stored = issued.reference.to_h                # save this with your order
provider.void(invoice: stored, reason: "客戶取消")
```

- `to_h` holds JSON-safe values only, so it fits a JSON column. `invoice_datetime` is an ISO 8601 string in UTC+8.
- A stored time has to carry its offset. `"2026-08-01 10:00"` is refused, so that it is not read in the wrong zone. A date alone, such as `"2026-08-01"`, is that day in Taipei.
- You can also pass the `InvoiceReference` itself.
- A plain invoice number works too. A provider that needs more raises `ValidationError` and names the field.
- To find an invoice without its number, query `invoice: { order_id: "ORDER_1" }`. The provider has to declare `QUERY_BY_ORDER_ID`.
- `void_allowance` takes `allowance:`. Pass the `AllowanceReference` from `AllowanceResult#reference`.

### Amounts and tax

The core computes the tax from the items:

- `price_mode` says if the item amounts include tax.
- `tax_type` is the tax type of the whole invoice. An item can have its own.
- `tax_rate` is the rate.

The result is `input.tax_breakdown`: the amount without tax, the tax and the amount with tax of each line, and the MIG totals. Adapters read it, and do not compute tax themselves. The core never changes your items.

Items with different tax types make a mixed-tax invoice (混合稅率). You do not ask for it. A provider without `MIXED_TAX` raises `UnsupportedError`.

`amount` is optional. Leave it out, and the core fills it in from the breakdown. Give it, and the core checks it against the breakdown, so your totals cannot drift from the items. An invoice follows F0401. For a consumer, the tax stays inside `sales_amount`. For a business buyer, `tax_amount` is `round(taxable sales × tax_rate)`:

```ruby
amount: { sales_amount: 100, tax_amount: 0, total_amount: 100 }  # 100 with tax, to a consumer (B2C)
amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }   # 100 with tax, to a business (B2B)
```

An allowance follows G0401: `sales_amount` excludes tax, for a consumer too. It takes `tax_type` and `tax_rate` from the invoice reference, so pass `issued.reference`, or give them yourself. There is no default, so a zero-rated invoice is never credited with 5% tax. When the invoice has mixed tax, give every item its `tax_type`.

```ruby
provider.allowance(
  invoice: issued.reference, allowance_id: "AL_1", price_mode: "TAX_INCLUSIVE",
  items: [{ description: "退貨", quantity: 1, unit_price: 100, amount: 100 }],
  amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }
)
```

### Errors

Every failure is a subclass of `Einvoice::Error`. It carries:

- a stable `#code`
- the provider's own `#raw_code` and `#raw_message`
- an optional `#reason`, which says what to do next
- `#group`, which says which side failed: `:invoice` (the request breaks a 財政部 rule, or the invoice is not in the state it needs) or `:provider` (the account, the connection, or the provider's own service)

Rescue one class, or all of them:

```ruby
begin
  provider.void(invoice: issued.reference, reason: "customer cancelled")
rescue Einvoice::ConflictError => e
  # Only :already_voided means that the invoice is voided. Another reason,
  # such as :void_blocked_by_allowance, means that it is not.
  raise unless e.reason == :already_voided
rescue Einvoice::Error => e
  e.code     # => :network, :auth, :not_found, …
  raise
end
```

The class tells you what to do next, the same way at every provider:

- `ValidationError`: the input breaks a MIG rule, so no provider takes it. Fix the input.
- `UnsupportedError`: this provider does not take the input, or does not have the feature. Another provider may take it.
- `NetworkError`: the request may not have reached the provider. You can retry it. See the table below.
- `reason: :rate_limited`, on any class: the provider asks you to slow down. Retry later.
- `ConflictError` with `reason: :retry_later`: the provider is still working on the invoice. Try again later.

After a timeout, the first request may have gone through:

| Operation | Retry? | How you know the first one went through |
| --- | --- | --- |
| `issue` | Yes, with the same `order_id` | `ConflictError` with `reason: :duplicate_order` |
| `void`, `void_allowance` | Yes. Nothing can be voided twice | `ConflictError` with `reason: :already_voided` |
| `allowance` at Amego | Yes, with the same `allowance_id` | Amego refuses a second one with `reason: :duplicate_allowance` |
| `allowance` at ECPay or ezPay | Check first | The provider assigns the allowance number, so the adapter cannot find it. Check the provider's back office |
| `allowance` at Tradevan | Check first | Tradevan takes `allowance_id`, but nobody has checked whether it refuses a repeat |

### Credentials and buyer data

- `inspect`, `to_s` and `pp` show a result's `raw` as `[FILTERED]`, because `raw` is the provider's response and holds the buyer's data. Read `#raw` directly when you need it.
- A `Buyer` shows its name, email, address and phone as `[FILTERED]` too, in every input and result. Its `ubn` stays. `InvoiceReference` and `IssueInvoiceResult` filter `buyer_name` in `inspect`, `to_s` and `pp` as well.
- `to_h` and the field values hold the invoice data, including personal data, for every input, result and reference. How a caller stores or passes them is up to the caller.
- An adapter's client shows its keys as `[FILTERED]`.
- `base_url` has to use https. Only localhost may use http, for tests. It must not carry a user, a password, a query or a fragment.

### Capabilities

A provider declares what it supports. Check a feature first, so that you do not find a gap only when a request fails.

```ruby
provider.supports?(Einvoice::Capability::FOREIGN_CURRENCY)  # => true / false
provider.assert_supports!(Einvoice::Capability::B2B)        # raises UnsupportedError if absent
provider.query_statuses                                     # => the statuses that query can return
```

[Providers at a glance](#providers-at-a-glance) shows what each provider declares.

## Provider notes

Everything above works the same at every provider. `issue`, `void`, `allowance`, `void_allowance` and `query` take the same unified input and return the same value types. Each section below lists only what differs.

### ECPay 綠界

```ruby
require "einvoice/ecpay"

provider = Einvoice::ECPay::Provider.new(
  merchant_id: "2000132",
  hash_key: "...",          # 16 bytes, server-side only
  hash_iv: "...",           # 16 bytes, server-side only
  mode: :production         # :test (default) targets the stage host
)
```

To try it without an account, use ECPay's published test credentials. Every developer shares them, so never use them for anything real:

```ruby
provider = Einvoice::ECPay::Provider.new(**Einvoice::ECPay::SANDBOX)
```

- **The adapter decides paper or electronic.** An invoice with a carrier or a donation is electronic (`Print=0`). Anything else prints, and ECPay then requires a buyer name, an address, and an email or a phone.
- **Void, allowance and a query by number need the invoice's issue date.** It comes from `invoice.invoice_datetime`. If the reference has an `order_id` instead, a query goes by order id, and a void or an allowance looks the date up first. A failed lookup raises `ProviderError` with `reason: :lookup_failed`. A plain number is not enough.
- **Void allowance needs the invoice number**, so pass the `AllowanceReference`, not only the allowance number.
- **Carrier validation**: `validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` asks ECPay whether a mobile barcode is registered. `validate_love_code("168001")` and `love_code_organ_name("168001")` check a 愛心碼. These ask ECPay, so they need this adapter and its credentials. `Einvoice::MOF::DonationCodes` ([below](#財政部-lookups)) checks a 愛心碼 at 財政部 and needs neither.
- **Anything else**: ECPay has about 25 more B2C endpoints, such as 延遲開立, 字軌設定, 列印 and 通知. Reach them through `provider.raw(path, payload)`. It applies the envelope, the encryption and the error mapping for you.
- The details and the open questions are in [`docs/providers/ecpay/b2c.md`](docs/providers/ecpay/b2c.md).

### Amego 光貿

```ruby
require "einvoice/amego"

provider = Einvoice::Amego::Provider.new(
  ban: "...",               # the seller's 統一編號
  app_key: "...",           # from Amego support, server-side only
  mode: :production         # :test (default) accepts only the shared test account
)
```

To try it without an account, use Amego's published test account. Every developer shares it, so never use it for anything real:

```ruby
provider = Einvoice::Amego::Provider.new(**Einvoice::Amego::SANDBOX)
```

Amego has one host for test and production. The account decides which one you use, so `mode:` checks the BAN instead: `:test` (default) accepts only the shared test account, and `:production` refuses it. `base_url:` does not change this, so a real BAN behind a proxy still needs `mode: :production`. Take `mode:` from where the app runs, not from the BAN, or the check always passes. Check a BAN in a settings form with `Einvoice::Amego.sandbox?(ban:)`.

- **Amego picks the invoice number** (自動配號). Check remaining numbers for the current period with `provider.remaining_numbers`.
- **Clock skew.** Amego rejects timestamps more than 60 seconds from its clock. Fetch it with `provider.server_time`. If your clock is off, pass `clock: -> { Time.now + offset }` when you build the provider.
- **A void is queued.** Amego accepts it at once, but a query right after it can still report the invoice as issued.
- **An allowance needs the original invoice's buyer and date.** The reference from `issue` or `query` carries `invoice_datetime`, `buyer_ubn` and `buyer_name`, so no extra query is needed. Store the reference with `to_h`, and pass it back as it is. When the name or the date is missing, the adapter queries the invoice. After 180 days, it looks in `invoice_list` for the invoice date. The allowance date is today (Asia/Taipei).
- **The allowance number is yours.** The adapter sends `allowance_id` as Amego's `AllowanceNumber`: at most 16 characters, and unique in the account.
- **Carrier validation**: `validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` asks Amego whether a mobile barcode is registered. For a 愛心碼, use `Einvoice::MOF::DonationCodes` ([below](#財政部-lookups)).
- **Anything else**: reach the other endpoints through `provider.raw(path, payload)`. Section 3 of the note lists them. `/json/time` is a `GET`, so use `server_time` for it.
- The details and the open questions are in [`docs/providers/amego/api.md`](docs/providers/amego/api.md).

### ezPay 簡單行動支付 (experimental)

```ruby
require "einvoice/ezpay"

provider = Einvoice::EzPay::Provider.new(
  merchant_id: "...",               # 商店代號
  hash_key: "...", hash_iv: "...",  # 32 and 16 bytes, server-side only
  mode: :test                       # or :production
)
```

- **Experimental.** ezPay has no shared test account, and nobody has run this adapter against ezPay. Its encryption and `CheckCode` match the samples in ezPay's manual byte for byte. Test it against your own test shop before you rely on it.
- **A query needs the random code.** The reference from `issue` or `query` has it.
- **An allowance needs the invoice's order id.** The reference has it. Without it, the adapter queries the invoice by number first. ezPay assigns the allowance number, so the adapter does not send `allowance_id`. The allowance date is today (Asia/Taipei).
- **A query cannot tell an allowance.** ezPay only says if an invoice is voided. An invoice that is not voided reads back with status `nil`.
- **A void waits for the upload.** ezPay uploads the day's invoices the next morning, and refuses a void before that.
- **Prices follow the category.** ezPay wants B2C prices with tax and B2B prices without. The adapter takes them from the core's breakdown, so any `price_mode` works. Item counts and unit prices must be whole numbers.
- **Anything else**: `provider.raw(path, version, fields)`, for example `provider.raw("/Api/invoice_touch_issue", "1.0", { ... })`.
- The details and the open questions are in [`docs/providers/ezpay/invoice.md`](docs/providers/ezpay/invoice.md).

### Tradevan 關貿 (DEFAULTAPI, experimental)

```ruby
require "einvoice/tradevan"

provider = Einvoice::Tradevan::DefaultAPI::Provider.new(
  acnt: "...", acntp: "...",
  key1: "...", key2: "...",          # 16 bytes each, server-side only
  base_url: "https://...",           # your Tradevan host; there is no default
  company_un: "12345678", org_id: "ABCDE",
  paper_print_mode: "0", invoice_alarm_mode: "4",
  invoice_paper_returned: "N", allowance_paper_returned: "N",
  member_carrier_type: "1K0001"      # only needed for MEMBER carriers
)
```

- **Experimental.** This adapter is ported from the 1.x client, its validators and its README examples. Tradevan does not publish its API docs, and nobody has run this adapter against the live API. Test it against your own account before you rely on it. The 1.x client stays on `1-x-stable`.
- **Void and allowance need the original `saleIdentifier`.** DEFAULTAPI identifies an invoice by it. The adapter takes it from `provider_options: { sale_identifier: }` first. Use this for an invoice that the 1.x client issued. Otherwise it builds the identifier from the reference's order id, or else queries the invoice by number. An allowance also needs the invoice date, from the reference or the same query. The reference from `issue` has all of these.
- **An allowance needs the tax type and rate** before any lookup. They come from the reference of `issue` or `query`. With only an invoice number, pass `tax_type:` and, for taxable items, `tax_rate:` in the allowance input.
- **Query status is often `nil`.** Nobody knows what DEFAULTAPI's status codes mean, so the adapter does not guess. `status` is `:allowance` when the invoice has an allowance, and `nil` otherwise. The raw code is in `result.raw["status"]`.
- **Prices include tax on the wire.** The adapter takes them from the core's breakdown, so any `price_mode` works. When the allowance response has no date, the allowance date is today (Asia/Taipei).
- **Anything else**: reach the other DEFAULTAPI endpoints through `provider.raw(path, params)`, for example `provider.raw("get/getInvoiceMarkInfo", { ... })`.
- The details and the open questions are in [`docs/providers/tradevan/defaultapi.md`](docs/providers/tradevan/defaultapi.md).

## Input rules

The core checks these rules before any request, so every provider gives the same answer. A broken rule raises `ValidationError`.

- A buyer `ubn` is 8 digits, a company's 統一編號. A B2B invoice needs one, and an explicit `category` has to agree with it.
- Totals are whole numbers and not negative. Item quantity, price and amount are numbers with at most 7 decimal places. An invoice item may be negative, as a discount line. An allowance item may not (MIG 4.1), and its amount is whole TWD (MIG G0401).
- A number can be an `Integer`, a `BigDecimal`, a `Rational`, a `Float` or a numeric string such as `"100"` or `"0.05"`. A `Float` is read through its shortest form, so `0.1` stays `0.1`.
- A mobile barcode is `/` and 7 characters. A citizen certificate is 2 letters and 14 digits. These formats come from the providers' docs, because the MIG lists only the carrier types. A 愛心碼 is 3 to 7 digits. The MIG also takes the recipient's 統一編號 in that field. But at the time of sale, the buyer gives a 愛心碼, so the core takes only that form.
- `tax_rate` is a decimal, such as `0.05`, and has to be a MIG rate. On an issue, the lines decide its default, not the header: `0.05` when a line is taxable, else `0`. A special-tax line needs a rate. A taxable line takes the general rate `0.05` only (營業稅法第 10 條). The other rates are for special tax.
- A zero-rated invoice needs `customs_clearance_mark`, `"1"` or `"2"` (MIG CustomsClearanceMark). It also needs `zero_tax_rate_reason`, `"71"` to `"79"` (MIG ZeroTaxRateReason).
- The amounts agree with the items ([Amounts and tax](#amounts-and-tax)).
- The MIG field lengths: `remark` 200, buyer `name` 60, `address` 100, `email` 400, `phone` 26, carrier `code` 400, item `description` 500, `unit` 6 and `remark` 120. A consumer's name must not be `0` to `0000`, and a carrier code must not start or end with a space. A provider with a shorter limit of its own raises `UnsupportedError`.
- A void reason is at most 20 characters. A void allowance reason defaults to `作廢折讓`.

The [unified model](docs/providers/README.md#the-unified-model) explains each rule and its source.

## 財政部 lookups

These clients use 財政部's own public services. They issue nothing and need no credentials, so they work with any provider, or before you pick one.

```ruby
require "einvoice/mof"

codes = Einvoice::MOF::DonationCodes.new

codes.lookup("2718")
# => #<data Einvoice::MOF::DonationCode code="2718",
#      name="社團法人台北市喜願協會", short_name="喜願協會",
#      ubn="92000392", city="臺北市">

codes.exist?("105")          # => false: well-formed, but not registered
codes.for_ubn("92000392")    # => every 愛心碼 that organisation holds
codes.all                    # => the whole dataset (~2,000, five requests)
```

`Input` does **not** call this client, on purpose. `Input` checks locally, and issuing an invoice must never depend on a third party being reachable. `Input` checks the shape of a 愛心碼. Whether the code is *registered* is a question you ask when it suits you: at order time, or once at boot through `#all`, to build your own set for offline checks.

The dataset needs no credentials today. But its published OpenAPI declares `api_key` and `oauth2` schemes. So a 401 or 403 raises `Einvoice::AuthError` that says so, and not a parse failure.

## Development

```bash
bin/setup          # install dependencies
bundle exec rspec  # run the specs
bundle exec rake   # default task: rspec
```

The shared examples in `spec/support/shared_examples/` are the executable contract. Every adapter runs `"an invoice provider"`, and every adapter's client runs `"a provider client"`. So a new adapter proves that it follows the unified model by including them. A new adapter also gets its own entry file, `lib/einvoice/<name>.rb`, that requires `einvoice`. `lib/einvoice.rb` does not load it, and `spec/spec_helper.rb` does.

To write a new adapter, start with the provider notes in [`docs/providers/`](docs/providers/README.md). Read them in this order:

1. the 財政部 MIG note, the standard that every provider follows
2. the ECPay note, the first adapter, to see how a note maps to code
3. the note for your provider
4. the shared examples above

The ECPay adapter is tested in three layers. Two of them run offline in CI:

1. **The contract, against a wire-format fake.** The shared examples run through an in-process fake that speaks the real protocol: the AES envelope, PHP url-encoding and ECPay's own RtnCodes. So a request passes only if the encryption and the field mapping are correct. The fake keeps state, so the contract can run issue, allowance and void in order.
2. **Recorded real responses (VCR).** `spec/einvoice/ecpay/recorded_spec.rb` replays cassettes from ECPay's stage host. So the field names, value types and error codes under test are ECPay's own, not our reading of the docs. To record again, raise the epoch in that spec, then run with `VCR_RECORD=1`. Cassettes only ever hold sandbox traffic.
3. **The live API, opt-in.** It keeps the other two honest:

   ```bash
   ECPAY_LIVE=1 bundle exec rspec spec/einvoice/ecpay/live_spec.rb
   ```

   It uses the public sandbox credentials by default, so it needs no setup. To use your own stage account, set `ECPAY_MERCHANT_ID`, `ECPAY_HASH_KEY` and `ECPAY_HASH_IV`. CI does not run it, because it needs the network and a shared sandbox.

Amego has a live spec too. It runs against Amego's public test account:

```bash
AMEGO_LIVE=1 bundle exec rspec spec/einvoice/amego/live_spec.rb
```

## License

The gem is available as open source under the terms of the [MIT License](http://opensource.org/licenses/MIT).
