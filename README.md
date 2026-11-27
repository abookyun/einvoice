# Einvoice

English | [繁體中文](README.zh-TW.md)

[![Build Status](https://github.com/abookyun/einvoice/actions/workflows/build.yml/badge.svg)](https://github.com/abookyun/einvoice/actions/workflows/build.yml) [![codecov](https://codecov.io/github/abookyun/einvoice/graph/badge.svg?token=yxJNmXiUyp)](https://codecov.io/github/abookyun/einvoice)

A provider-agnostic **Taiwan e-invoice SDK** (財政部 MIG 4.1). The core models the five operations once: issue (開立), void (作廢), allowance (折讓), void-allowance (折讓作廢) and query (查詢). It has a unified value model and an `Einvoice::Provider` contract. Each value-added center is a thin adapter that maps the unified model to its wire format and back, so your business code does not depend on one center.

> **2.0 is a ground-up rewrite, and the 1.x line is now in maintenance mode.** 1.x was a single-provider (Tradevan) wire-format client with a different API. If you depend on that, pin `~> 1.4`. It continues on the [`1-x-stable`](https://github.com/abookyun/einvoice/tree/1-x-stable) branch. 2.0's unified model is not backward compatible. To move to 2.0, read [Upgrading from 1.x to 2.0](docs/upgrading-to-2.0.md).

## What this is

Every Taiwan value-added center wraps the same MOF MIG spec; only the wire format (field names, signing, envelope) differs. This SDK models the operations once and keeps each provider a thin adapter. Application code depends only on `Einvoice::Provider` and the unified types, so moving to another center starts with a new constructor. The centers still differ in what they can do. Each adapter says so through its capabilities, `query_statuses` and `UnsupportedError`, so you can check a center before you switch to it.

## Status

Under active development toward 2.0. The provider-agnostic **core** is in place: value types, the `Provider` contract, capabilities, the normalized error hierarchy, input validation, and an in-memory `MockProvider`. The first real adapter, **ECPay (綠界)**, ships with it. It has the five operations plus carrier validation, verified against ECPay's public stage API.

A second adapter, **Amego 光貿**, covers the five operations and is checked against Amego's public test account.

An **ezPay 簡單行動支付** adapter is experimental: it is built from ezPay's public manuals, and has not run against ezPay.

A **Tradevan 關貿 DEFAULTAPI** adapter is experimental: it is ported from the 1.x client and has not been run against the live API.

Other centers follow. Coverage and completeness for those will vary: their docs are less complete and they have no public sandbox, so an adapter built from docs alone carries some uncertainty until real production use confirms it.

## Installation

2.0 is in alpha, and its API can still change between alphas. Pin the exact version:

```ruby
gem "einvoice", "2.0.0.alpha2"
```

To follow the latest work, install from the `2.0.0-alpha` branch instead:

```ruby
gem "einvoice", git: "https://github.com/abookyun/einvoice", branch: "2.0.0-alpha"
```

`require "einvoice"` loads the core and `MockProvider` only. Require the provider you use, and only that one is loaded:

```ruby
require "einvoice/ecpay"  # or einvoice/amego, einvoice/ezpay, einvoice/tradevan
require "einvoice/mof"    # the 財政部 lookups, if you use them
```

## Usage

Depend on the `Einvoice::Provider` contract, not a concrete adapter. Every provider is constructed per-instance (no global configuration), so a multi-merchant app just holds one provider per set of credentials.

```ruby
# Any adapter — here the in-memory reference provider — is an Einvoice::Provider.
provider = Einvoice::MockProvider.new

result = provider.issue(
  order_id: "ORDER_1",
  buyer: { email: "buyer@example.com" },       # a ubn present ⇒ B2B (三聯式)
  items: [
    { description: "咖啡拿鐵", quantity: 1, unit_price: 100, amount: 100 }
  ],
  tax_type: "TAXABLE",
  price_mode: "TAX_INCLUSIVE",
  carrier: { type: "MEMBER" }
)

result.invoice_number   # => "MK10000000"
result.status           # => :issued

invoice = provider.query(invoice: result.reference)
invoice.status          # => :issued, or nil when the provider cannot tell
provider.query_statuses # => [:issued, :voided, :allowance]

provider.void(invoice: result.reference, reason: "客戶取消")
```

`result.reference` is an `InvoiceReference`. It holds the facts about the invoice that providers ask for when you void, credit or query it later: the number, `invoice_datetime`, `random_code`, `order_id`, `total_amount`, `buyer_ubn`, and its `tax_type` and `tax_rate`. Store `result.reference.to_h` with your order. It holds JSON-safe values only (`invoice_datetime` is an ISO 8601 string in UTC+8), so it survives a JSON column. Pass it back as it is as `invoice:`, or pass the reference itself. A stored time has to carry its offset: `"2026-08-01 10:00"` is refused rather than read in the wrong zone, and a plain `"2026-08-01"` is that day in Taipei. A plain invoice number also works, but a provider that needs more raises `ValidationError` and names the field. To find an invoice without its number, query `invoice: { order_id: "ORDER_1" }` on a provider that declares `QUERY_BY_ORDER_ID`. `void_allowance` takes `allowance:`, an `AllowanceReference` from `AllowanceResult#reference`.

Inputs accept plain hashes (string or symbol keys). Enum fields take the canonical symbol (`:taxable`) or a wire-style string (`"TAXABLE"`). They are validated and coerced into immutable value objects before anything hits the network; a malformed request raises `Einvoice::ValidationError` locally. A value object you build with `.new` goes through the same checks.

The checks:

- A buyer `ubn` is 8 digits, a company's 統一編號. (MIG 表 4-7 allows a BAN of 8 to 10 digits; the 9- and 10-digit forms are not used for a buyer.) A B2B invoice needs one, and an explicit `category` has to agree with it.
- Totals are whole numbers and not negative. Item quantity, price and amount are numbers with at most 7 decimal places. An invoice item may be negative, as a discount line. An allowance item may not (MIG 4.1), and its amount is whole TWD (MIG G0401).
- A number can be an `Integer`, a `BigDecimal`, a `Rational`, a `Float` or a numeric string such as `"100"` or `"0.05"`. A `Float` is read through its shortest form, so `0.1` stays `0.1`.
- A mobile barcode is `/` and 7 characters. A citizen certificate is 2 letters and 14 digits. These formats come from the providers' docs; the MIG lists the carrier types only. A 愛心碼 is 3 to 7 digits. The MIG also takes the recipient's 統一編號 here, but at the time of sale the buyer gives a 愛心碼, so the core takes that form only.
- `tax_rate` is a decimal, such as `0.05`, and has to be a MIG rate. On an issue the lines decide its default, not the header: `0.05` when a line is taxable, else `0`. A special-tax line needs it. A taxable line takes the general rate `0.05` only (營業稅法第 10 條). The other rates are for special tax.
- A zero-rated invoice needs `customs_clearance_mark`, `"1"` or `"2"` (MIG CustomsClearanceMark). It also needs `zero_tax_rate_reason`, `"71"` to `"79"` (MIG ZeroTaxRateReason).
- The amounts agree with the items (below).
- The MIG field lengths: `remark` 200, buyer `name` 60, `address` 100, `email` 400, `phone` 26, carrier `code` 400, item `description` 500, `unit` 6 and `remark` 120. A consumer's name must not be `0` to `0000`, and a carrier code must not start or end with a space. A provider with a shorter limit of its own raises `UnsupportedError`.
- A void reason is at most 20 characters. A void allowance reason defaults to `作廢折讓`.

### Amounts and tax

The core computes the tax from the items. `price_mode` says if the item amounts include tax, `tax_type` is the type of the whole invoice (an item can have its own), and `tax_rate` is the rate. The result is `input.tax_breakdown`: the net amount, tax and gross amount of each line, and the MIG totals. Adapters read it and do not compute tax themselves. The core never changes your items.

`amount` is optional. Leave it out, and the core fills it from the breakdown. Give it, and it is checked against the breakdown, so your own totals cannot drift from the items. An invoice follows F0401: for a consumer the tax is inside `sales_amount` and `tax_amount` is `0`. For a business buyer `tax_amount` is `round(taxable sales × tax_rate)`:

```ruby
amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }  # 100 with tax, to a business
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

Every failure is an `Einvoice::Error` subclass carrying a stable `#code`, the provider's `#raw_code` / `#raw_message`, and an optional action-oriented `#reason`. `#group` tells which side failed: `:invoice` (the request breaks a rule of the MOF, or the invoice is not in the state it needs) or `:provider` (the account, the connection, or the provider's own service). Rescue precisely or broadly:

```ruby
begin
  provider.void(invoice: invoice.reference, reason: "customer cancelled")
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
- `UnsupportedError`: this provider does not take the input, or lacks the feature. Another provider may take it.
- `NetworkError`: the request may not have reached the provider. Retry it. After a timeout on `issue`, the invoice may exist anyway. Retry with the same `order_id`: a `ConflictError` with `reason: :duplicate_order` tells you that it does.
- After a timeout on `allowance`, a retry can credit twice, so check first. Amego takes your `allowance_id` and refuses a second one with `reason: :duplicate_allowance`. ECPay and ezPay assign the allowance number themselves, so the adapter cannot find an allowance that went through. Check the provider's back office before you retry. Tradevan takes `allowance_id` too, but nobody has checked whether it refuses a repeat.
- After a timeout on `void` or `void_allowance`, a retry is safe, because nothing can be voided twice. A `ConflictError` with `reason: :already_voided` means that the first one went through.
- `reason: :rate_limited`, on any class: the provider asks you to slow down. Retry later.
- `ConflictError` with `reason: :retry_later`: the provider is still working on the invoice. Try again later.

### Credentials and buyer data

- `inspect`, `to_s` and `pp` show results with `raw=[FILTERED]`, because `raw` is the provider's response and holds the buyer's data. Read `#raw` directly when you need it. A `Buyer` shows its name, email, address and phone as `[FILTERED]` too, inside every input and result; its `ubn` stays. An adapter's client shows its keys as `[FILTERED]`.
- `base_url` has to use https. Only localhost may use http, for tests. It must not carry a user, a password, a query or a fragment.

### Capabilities

A provider declares what it supports; feature-detect instead of discovering a gap when a request fails.

```ruby
provider.supports?(Einvoice::Capability::FOREIGN_CURRENCY)  # => true / false
provider.assert_supports!(Einvoice::Capability::B2B)        # raises UnsupportedError if absent
provider.query_statuses                                     # => the statuses that query can return
```

## Providers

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

Everything above works unchanged. `issue` / `void` / `allowance` / `void_allowance` / `query` take the same unified input and return the same value types. The AES-128-CBC envelope, ECPay's two layers of result codes, and its field rules stay inside the adapter.

To try it without an account, use ECPay's published sandbox credentials (shared with every other developer, never for anything real):

```ruby
provider = Einvoice::ECPay::Provider.new(**Einvoice::ECPay::SANDBOX)
```

A few things worth knowing:

- **Paper vs. electronic is derived.** An invoice with a carrier or a donation is electronic (`Print=0`); anything else prints, and ECPay then requires a buyer name, an address, and an email or a phone.
- **Mixed tax rates are derived too.** Items that disagree on `tax_type` produce a 混合稅率 (TaxType 9) invoice; you don't ask for it explicitly.
- **Void, allowance and a query by number need the invoice's issue date.** It comes from `invoice.invoice_datetime`. If the reference has an `order_id` instead, a query goes by order id, and a void or an allowance looks the date up first. A failed lookup raises `ProviderError` with `reason: :lookup_failed`. A plain number is not enough.
- **Void allowance needs the invoice number**, so pass the `AllowanceReference`, not only the allowance number.
- **No foreign currency.** ECPay's B2C API has no such field, so a non-TWD `currency` raises `UnsupportedError` rather than being filed as TWD.
- **A taxable invoice is 5%.** ECPay fixes the rate by tax type, so another `tax_rate` raises `UnsupportedError`.
- **Carrier validation**: `validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` (the `Provider` method behind `CARRIER_VALIDATION`; ECPay can check a mobile barcode only), `validate_love_code("168001")`, `love_code_organ_name("168001")`. These ask ECPay, so they need this adapter and its credentials. For 愛心碼 there is also `Einvoice::MOF::DonationCodes` (below), which asks 財政部 directly and needs neither.
- **Anything else**: ECPay has ~25 further B2C endpoints (延遲開立, 字軌設定, 列印, 通知 …). Reach them through `provider.raw(path, payload)`, which applies the envelope, encryption and error mapping for you.

### Amego 光貿

```ruby
require "einvoice/amego"

provider = Einvoice::Amego::Provider.new(
  ban: "12345678",          # the seller's 統一編號
  app_key: "..."            # from Amego support, server-side only
)
```

To try it without an account, use Amego's published test account (shared with every other developer, never for anything real): `Einvoice::Amego::Provider.new(**Einvoice::Amego::SANDBOX)`. Amego has one host for test and production. The account decides which one you use.

- **Amego picks the invoice number** (自動配號).
- **A void is queued.** Amego accepts it at once, but a query right after it can still report the invoice as issued.
- **An allowance needs the original invoice's buyer and date.** The reference has the date and the 統一編號, but not the buyer's name, so the adapter queries the invoice for it. Pass `provider_options: { buyer_name: }` to skip the query, for example for an invoice older than 180 days. The allowance date is today (Asia/Taipei).
- **The allowance number is yours.** `allowance_id` is sent as Amego's `AllowanceNumber` (max 16, unique in the account).
- **Mixed tax rates are derived** from the items, as with ECPay.
- **Not supported**: special tax rates and foreign currency. `tax_rate` must be 0 or 0.05.
- **Carrier validation**: `validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` asks Amego whether a mobile barcode is registered. Amego can check a mobile barcode only. For 愛心碼, use `Einvoice::MOF::DonationCodes` (below).
- **Anything else**: reach the other endpoints through `provider.raw(path, payload)`. Section 3 of the note lists them.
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
- **An allowance needs the invoice's order id.** The reference has it. Without it, the adapter queries the invoice by number first. ezPay assigns the allowance number, so `allowance_id` is not sent. The allowance date is today (Asia/Taipei).
- **A query cannot tell an allowance.** ezPay only says if an invoice is voided. An invoice that is not voided reads back with status `nil`. `query_statuses` is `[:voided]`.
- **A void waits for the upload.** ezPay uploads the day's invoices the next morning, and refuses a void before that.
- **Prices follow the category.** ezPay wants B2C prices with tax and B2B prices without. The adapter takes them from the core's breakdown, so any `price_mode` works. Item counts and unit prices must be whole numbers.
- **Not supported**: query by order id, special tax rates, foreign currency, mixed tax on a B2B invoice, and the carrier check APIs. `tax_rate` must be 0 or 0.05.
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
- **Void and allowance need the original `saleIdentifier`.** DEFAULTAPI identifies an invoice by it. The adapter takes it from `provider_options: { sale_identifier: }` (use this for an invoice that the 1.x client issued), else builds it from the reference's order id, else queries the invoice by number. An allowance also needs the invoice date, from the reference or the same query. The reference from `issue` has all of these.
- **An allowance needs the tax type and rate** before any lookup. They come from the reference of `issue` or `query`. With only an invoice number, pass `tax_type:` and, for taxable items, `tax_rate:` in the allowance input.
- **Query status is often `nil`.** The meaning of DEFAULTAPI's status codes is unknown, so the adapter does not guess. `status` is `:allowance` when the invoice has an allowance, and `nil` otherwise. `query_statuses` is `[:allowance]`. The raw code is in `result.raw["status"]`.
- **Prices include tax on the wire.** The adapter takes them from the core's breakdown, so any `price_mode` works. A taxable `tax_rate` must be 0.05. When the allowance response has no date, the allowance date is today (Asia/Taipei).
- **Not supported**: query by order id, mixed tax, the special tax rate, and foreign currency.
- **Anything else**: reach the other DEFAULTAPI endpoints through `provider.raw(path, params)`, for example `provider.raw("get/getInvoiceMarkInfo", { ... })`.
- The details and the open questions are in [`docs/providers/tradevan/defaultapi.md`](docs/providers/tradevan/defaultapi.md).

## 財政部 lookups

Provider-independent clients for 財政部's own public services. They issue nothing and hold no credentials, so they work whichever center you use, or before you have picked one.

```ruby
require "einvoice/mof"

codes = Einvoice::MOF::DonationCodes.new

codes.lookup("2718")
# => #<data Einvoice::MOF::DonationCode code="2718",
#      name="社團法人台北市喜願協會", short_name="喜願協會",
#      ubn="92000392", city="臺北市">

codes.exist?("105")          # => false — well-formed, not registered
codes.for_ubn("92000392")    # => every 愛心碼 that organisation holds
codes.all                    # => the whole dataset (~2,000, five requests)
```

This is **not** wired into `Input`, and deliberately so: validation there is local and synchronous, and issuing an invoice must never depend on a third party being reachable. `Input` checks the shape of a 愛心碼; whether it is *registered* is a question you ask when it suits you: at order time, or once at boot via `#all` to build your own set for offline checks.

The dataset needs no credentials today. Its published OpenAPI declares `api_key` and `oauth2` schemes even so, so a 401/403 raises `Einvoice::AuthError` saying exactly that rather than surfacing as a parse failure.

## Development

```bash
bin/setup          # install dependencies
bundle exec rspec  # run the specs
bundle exec rake   # default task: rspec
```

The shared examples in `spec/support/shared_examples/` are the executable contract. Every adapter runs `"an invoice provider"`, and every adapter's client runs `"a provider client"`, so a new adapter proves that it honours the unified model by including them. A new adapter also gets its own entry file, `lib/einvoice/<name>.rb`, that requires `einvoice`. `lib/einvoice.rb` does not load it, and `spec/spec_helper.rb` does.

To write a new adapter, start with the provider notes in [`docs/providers/`](docs/providers/README.md). Read them in this order: the MOF MIG note (the standard every provider follows), then the ECPay note (the first adapter, to see how a note maps to code), then the note for your provider, and then the shared examples above.

The ECPay adapter is tested in three layers, two of which run offline in CI:

1. **The contract, against a wire-format fake.** The shared examples run through an in-process fake that speaks the real protocol: the AES envelope, PHP url-encoding and ECPay's own RtnCodes. So a request only passes if the encryption and field mapping are genuinely correct. It is stateful, which is what lets the contract drive issue → allowance → void as a sequence.
2. **Recorded real responses (VCR).** `spec/einvoice/ecpay/recorded_spec.rb` replays cassettes captured from ECPay's stage host, so the field names, value types and error codes under test are ECPay's own rather than our reading of the docs. Re-record with `VCR_RECORD=1` after bumping the epoch in that spec. Cassettes only ever hold sandbox traffic.
3. **The live API, opt-in.** What keeps the other two honest:

   ```bash
   ECPAY_LIVE=1 bundle exec rspec spec/einvoice/ecpay/live_spec.rb
   ```

   It defaults to the public sandbox credentials, so no setup is needed; override with `ECPAY_MERCHANT_ID` / `ECPAY_HASH_KEY` / `ECPAY_HASH_IV` to point it at your own stage account. Excluded from CI because it needs the network and a shared sandbox.

Amego has a live spec too. It runs against Amego's public test account:

```bash
AMEGO_LIVE=1 bundle exec rspec spec/einvoice/amego/live_spec.rb
```

## License

The gem is available as open source under the terms of the [MIT License](http://opensource.org/licenses/MIT).
