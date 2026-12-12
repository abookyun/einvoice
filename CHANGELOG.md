# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [2.0.0.beta2] - 2026-12-12

This release is about Amego. It has two breaking changes, both under Changed: `mode:` and `provider_options[:buyer_name]`.

### Changed
- **Amego takes `mode:`, and it checks the account.** `:test` (the default) accepts only the shared test account, BAN `12345678`. `:production` refuses it. Both raise `ValidationError`. Amego has one host for test and production, so `mode:` cannot pick a host, as it does at ECPay and ezPay. `base_url:` does not change the check. Pass `mode: :production` with real credentials, also behind a proxy. Take it from where the app runs, not from the BAN.
- **An Amego allowance no longer reads `provider_options[:buyer_name]`.** The name now comes from the reference, or from a query when the reference has none. An old call gets no error, and the option is ignored. A reference stored with `to_h` under 2.0.0.beta1 has no `buyer_name`, so add the name to the stored hash: `invoice: stored.merge("buyer_name" => name)`.

### Added
- **`buyer_name` in `InvoiceReference` and `IssueInvoiceResult`.** It is the name sent on the invoice, and `issue` and `query` fill it. `inspect`, `to_s` and `pp` show it as `[FILTERED]`. An Amego allowance takes the name from here, so it needs no query.
- **An Amego allowance after 180 days.** When the reference has no name, the adapter queries the invoice. After 180 days, `invoice_query` gives code `51`. The adapter now looks in `invoice_list` for the invoice date. Before, the allowance failed.
- **Amego helpers.** `Einvoice::Amego.sandbox?(ban:)` checks a BAN in a settings form, without raising. `#server_time` reads Amego's clock from `GET /json/time`. `Amego::Provider#remaining_numbers` counts the 自動配號 numbers left in a period.

### Fixed
- **Amego `raw` can call endpoints that take no data.** `Client#request` and `Provider#raw` take no payload, or `nil`. They send an empty `data` and sign it, as `/json/lottery_type` needs.
- **Amego error codes.** `3040192` (the print format failed) was a `ValidationError`. It is a `ProviderError` now. Codes that the tables left out now have a class: the allowance field errors `4040112` to `4040145`, and the conflict and field errors of `g0401`, `f0501` and `g0501`. Code `51` has `Reason::PAST_DEADLINE`. `9000113` (a mobile barcode that is not registered) is a `NotFoundError` with `Reason::CARRIER_NOT_REGISTERED`. `validate_carrier` still returns `false` for it.

## [2.0.0.beta1] - 2026-12-02

2.0 moves to `main`. The API may still change before 2.0.0. From 2.0.0 on, the gem follows Semantic Versioning, with the limits that the README lists.

### Changed
- **Ruby 3.3 or newer is required.** Ruby 3.2 reached its end of life in March 2026. 2.0.0.alpha2 still runs on 3.2.
- **An allowance item amount has to be whole TWD.** MIG G0401 wants each item amount without tax as an integer, and the line tax is an integer too. The core used to take 7 decimal places here, as on an invoice, and split 10.5 into 9.5 and a tax of 1. Quantity and unit price may still have decimals.
- **A taxable line takes the general rate 0.05 only.** The law sets the general rate at 5% to 10% (營業稅法第 10 條), and 0.05 is the only MIG rate in that range. The other MIG rates are for special tax. Every adapter refused another rate already, but the core and `MockProvider` took it.
- **A zero-rated invoice needs `zero_tax_rate_reason`.** The MIG requires it with `customs_clearance_mark` (F0401). The core did not ask for it, because ECPay can take it from its back office. The reason goes to the MOF in the end, so the caller now gives it at every provider.
- **A bad number in a provider's response raises `ProviderError`.** The adapters read the numbers in a response with the parser that reads the input. Before, a value such as `"abc"` could read as `0`, and a total of `99.6` as `99`, with no error. A missing item number now reads as `nil`, not `0`. ECPay and Amego need every total, because their live responses always have them. ezPay and Tradevan read a missing total as `0`, because no live response shows them. An ezPay query also checks that its totals add up.
- **An Amego query reads the tax type from `tax_type`.** The adapter worked the type out from the items, and read it as `nil` when an item had no type. An item without a type now takes the invoice's type, unless the invoice is `MIXED`.
- **A queried ezPay item takes the invoice's tax type.** ezPay sends `ItemTaxType` on a mixed-tax invoice only, so the other items read back with no tax type. They now take the invoice's `TaxType`.

### Removed
- **`TaxBreakdown::Line#net_unit_price`.** No adapter used it. The adapters that need a price without tax (Amego allowances, ezPay) take the line amount over the quantity instead, because the unit price can miss the amount by the rounding of the line tax.
- **The `provider:` keyword of `#tax_breakdown`.** The core checks the input before it computes the breakdown, so the breakdown raises no error and has no use for a provider name. Call `input.tax_breakdown` with no arguments.

### Fixed
- **An ECPay query reads the tax type from `IIS_Tax_Type`.** The adapter worked the type out from the items instead. An item without `ItemTaxType` then made a taxable invoice read as `MIXED`, or with no tax type at all. An item without a type now takes the invoice's type, unless the invoice is `MIXED`.

## [2.0.0.alpha2] - 2026-11-20

2.0 is a rewrite. 1.x was a client for one provider, Tradevan. 2.0 has one interface for several providers, so application code does not depend on one provider. **2.0 is not backward compatible.** 1.x stays in maintenance on `1-x-stable`. Pin `~> 1.4` if you depend on it. To move to 2.0, read [Upgrading from 1.x to 2.0](docs/upgrading-to-2.0.md).

### Added
- **One interface for every provider.** `Einvoice::Provider` has the five operations: `issue`, `void`, `allowance`, `void_allowance` and `query`. They take plain hashes or value objects, and return value types (`Data.define`).
- **Load only the provider you use.** `require "einvoice"` loads the core. Each adapter loads with its own `require`, such as `require "einvoice/ecpay"`, and so do the 財政部 lookups (`require "einvoice/mof"`). 2.0 has no runtime dependencies.
- **Checks before the call.** Input is checked locally, and a bad request raises `Einvoice::ValidationError` before anything goes over the network. The core checks the MIG rules that hold at every provider, so every provider answers them alike: for example the 統一編號, the 愛心碼 (3 to 7 digits), carrier codes, the MIG tax rates and the MIG field lengths. The README lists them.
- **The core computes tax.** For an issue and an allowance, the core computes the tax of every line and the MIG totals from the items, `price_mode`, `tax_type` and `tax_rate`, as `#tax_breakdown`. Adapters do not compute tax, so the same input gets the same tax at every provider. `amount` is optional: without it, the core fills it in. A given `amount` is checked against the breakdown, by F0401 for an invoice and G0401 for an allowance.
- **References.** Issue, query and allowance results return a `#reference` that holds what a provider asks for later. Pass it to `void`, `allowance` and `query`, and you do not need to know each provider's needs. `reference.to_h` is JSON-safe, so you can store it with your order. A time without an offset is refused when it is read back. An allowance takes its tax type and rate from the reference, with no default, so a zero rated invoice is not credited with tax. An allowance item may not be negative (MIG 4.1). An invoice item may be, as a discount line.
- **MIG names and types.** Dates are `invoice_datetime` (a `Time` in UTC+8), `allowance_date` (a `Date`) and `cancel_datetime`. A zero rated invoice takes `customs_clearance_mark` and `zero_tax_rate_reason`.
- **Errors you can act on.** Every failure is an `Einvoice::Error` with a stable `#code`. `#group` says which side failed, the invoice or the provider, and `#reason` says what to do next. For example, `:already_voided` on a void is safe to treat as done, but `:allowance_blocked_by_void` means that no credit was made. A `ValidationError` means that no provider takes the input. An `UnsupportedError` means that this provider does not take it, but another one may. A `NetworkError` can be retried. `#raw_code` and `#raw_message` keep the provider's own answer.
- **Capabilities.** Each provider declares the optional features it has, such as B2B, mixed tax, query by order id and carrier validation (`#supports?`, `#validate_carrier`). A missing feature raises `UnsupportedError`. `#query_statuses` lists the statuses that `query` can return, because some providers cannot tell every state.
- **`Einvoice::MockProvider`**, an in-memory provider for testing your application. It follows the same contract and the same invoice states as a real adapter.
- **ECPay (綠界)**, the first adapter. Its live spec runs against ECPay's public stage, and its specs replay responses recorded there.
- **Amego (光貿).** Its live spec runs against Amego's public test account.
- **ezPay (簡單行動支付), experimental.** Built from ezPay's manuals, and checked against their samples. Nobody has run it against ezPay, so test it against your own test shop first.
- **Tradevan (關貿) DEFAULTAPI, experimental.** Ported from the 1.x client. Nobody has run it against the live API, so test it against your own account first.
- **`Einvoice::MOF::DonationCodes`**, which looks up a 愛心碼 in 財政部's open data, in place of the list that 1.x shipped.
- **Data kept out of logs.** `inspect`, `to_s` and `pp` show a result's raw response, a buyer's personal data and a client's credentials as `[FILTERED]`. `base_url` must use https (localhost may use http), and must not carry a user, a password, a query or a fragment.

Each provider's note in `docs/providers/` gives its mapping, its limits and what was verified, and how sure we are of each.

### Removed
- The 1.x Tradevan layer (`Client`, `Configuration`, `Connection`, `Result` and the Tradevan models). The unified core and the adapters replace it. Tradevan DEFAULTAPI is back as an adapter.
- `lib/einvoice/donation_unit_list.json` and the scheduled workflow that refreshed it. `Einvoice::MOF::DonationCodes` looks the codes up live.

## [1.5.0] - 2026-09-11

### Fixed
- Tradevan `IssueData#payload` and `VoidData#payload` now exclude `context_for_validation`. On Rails 8 this internal ivar was sent as a business field once `valid?` had run, and Tradevan rejected the whole request. Thanks @dlackty.

### Changed
- **Ruby 3.1 or newer is now required.** CI covers 3.1 through 3.4.
- **Faraday 2 is now required** (`~> 2.1`); `faraday_middleware` is gone, replaced by a built-in `Faraday::Response::ParseXml`. If you pin `faraday` to 1.x, stay on 1.4.0.
- `Einvoice::Utils` and the `gyoku` dependency have been removed. Nothing in the gem called them.

### Internal
- Added request-level Tradevan provider specs.
- CI runs on `1-x-stable`; the donation unit list task parses with `CSV`.
- README documents the allowance operations and 1.x maintenance mode.

## [1.4.0] - 2026-08-08

### Changed
- **TLS certificate verification is now enabled by default.** Previously every request was sent with `ssl: { verify: false }`, regardless of configuration. If you were relying on that behavior (e.g. against an endpoint with an incomplete certificate chain), set `config.ssl_verify = false` or pass `ssl_verify: false` to `Provider.new` to restore the old behavior.
- `Client` now delegates to the provider via `public_send` instead of `send`, and implements `respond_to_missing?`. Private provider methods (e.g. `encrypt`, `connection`) are no longer reachable through `Client`.

### Fixed
- `TotalValidator` comparison was inverted and compared a `String` against an `Integer`, so it never actually validated anything. It now correctly fails when `total` doesn't match the sum of item totals.
- `AllowanceNumberValidator` and `IssueItem#invoiceTime`'s format regexp had broken escape sequences (`\A` and `\d` collapsing to literal characters in a double-quoted string), causing them to reject all valid input.
- `ItemListValidator` pushed directly onto `record.errors[:itemList]`, which is deprecated in Rails 6.1 and removed in 7.0. It now uses `errors.add` and actually registers errors again.
- Tradevan response decoding used `JSON.load`, which is unsafe for untrusted input. Switched to `JSON.parse`.
- `lib/einvoice/donation_unit_list.json` was stale since 2023-12 (the scheduled update workflow had been silently broken), causing `DonationUnitValidator` to reject currently valid donation codes and accept retired ones. The list has been refreshed (~340 entries changed).

### Added
- Specs for `Client` delegation, `Configuration#ssl_verify`, `Provider#connection` SSL behavior, the validator fixes above, and the previously-untested `decode_tradevan` middleware.

### Internal
- CI coverage reporting migrated from Code Climate (discontinued) to Codecov.
- The scheduled `cron.yml` workflow that refreshes the donation unit list has been repaired — it depended on two archived GitHub Actions (`actions/setup-ruby`, `mikeal/publish-to-github-action`) and hadn't run successfully since 2023-12.

---

Versions prior to 1.4.0 were not tracked in this file. See the [release history](https://github.com/abookyun/einvoice/releases) and [commit log](https://github.com/abookyun/einvoice/commits/main/) for earlier changes.
