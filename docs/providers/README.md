# Provider references

English | [繁體中文](README.zh-TW.md)

These notes are for people who build or maintain an adapter. They are not user documentation.

Each provider publishes its API in its own way. Some publish full public docs. Some only send a PDF to customers. Some publish nothing. We read what the provider gives us, and then we write down the parts that adapter work needs, in one shape for every provider.

The provider docs belong to the provider. We link to them, and we do not copy their text into this repository. Each note is our own summary.

## The MOF standard

All providers send their invoices to the Ministry of Finance in the formats of the MIG. So the MIG is the reference when a provider's docs are unclear, or when two providers disagree. Read it first.

| Standard | Version | Note |
| --- | --- | --- |
| MIG 電子發票資料交換標準訊息建置指引 | 4.1 | [mof/mig-4.1/](mof/mig-4.1/README.md) |

The MOF also runs an open data API. `Einvoice::MOF::DonationCodes` uses it to check donation codes: [mof/ods-api.md](mof/ods-api.md).

## Providers

| Provider | API | Adapter in 2.x | Note |
| --- | --- | --- | --- |
| Amego 光貿 | 電子發票 API | `Einvoice::Amego::Provider` | [amego/api.md](amego/api.md) |
| ECPay 綠界 | B2C 電子發票 API | `Einvoice::ECPay::Provider` | [ecpay/b2c.md](ecpay/b2c.md) |
| ezPay 簡單行動支付 | 電子發票 API (EZP_INVI 1.2.2) | `Einvoice::EzPay::Provider` (experimental) | [ezpay/invoice.md](ezpay/invoice.md) |
| Tradevan 關貿 | DEFAULTAPI | `Einvoice::Tradevan::DefaultAPI::Provider` (experimental) | [tradevan/defaultapi.md](tradevan/defaultapi.md) |

### Providers at a glance

Details and sources are in each note.

| | ECPay | Amego | ezPay | Tradevan DEFAULTAPI |
| --- | --- | --- | --- | --- |
| Verified | Adapter built. Stage runs recorded (2026-08) | Adapter built. Live spec passed on the test account (2026-10) | Experimental adapter. Crypto matches the manual's samples. No live run | Experimental adapter, tested against our fake only. 1.x code in production. No account today |
| Request | JSON, `Data` in AES-128-CBC | Form, JSON in `data`, MD5 `sign` | Form, query string in AES-256-CBC (hex) | Query param `v`, AES-128-CBC with zero padding, two keys |
| Test account | Public, shared | Public, shared | Own test shop | None. Hosts unknown |
| Void needs | Number, invoice date, reason (max 20) | Number. Reason optional | Number, reason (max 6 Chinese chars) | Number, order id (`saleIdentifier`) |
| Void timing | Right away | Queued. May not be done yet | Only after the next day's upload | Unknown |
| Allowance amounts | Tax included | Tax excluded, tax per item | Either | The header has all three: without tax, tax, with tax |
| Allowance number | ECPay assigns | Seller assigns | ezPay assigns | Unknown |
| Query by number needs | Invoice date | Nothing more (180 days) | Random code | Nothing more |

## The unified model

Section 4 of every note maps the provider onto these rules. The core types follow them.

**References.** Void, allowance and query take `invoice:`. It is an `InvoiceReference`, or a plain invoice number. Void allowance takes `allowance:`. It is an `AllowanceReference`, or a plain allowance number. The results of issue, query and allowance return a reference as `#reference`. A reference holds the facts about an existing document that providers ask for:

| Reference | Fields |
| --- | --- |
| `InvoiceReference` | `number`, `invoice_datetime`, `random_code`, `order_id`, `total_amount`, `buyer_ubn` (`nil` for a consumer), `buyer_name` (the name sent on the invoice), `tax_type` (`:mixed` when the items differ), `tax_rate` |
| `AllowanceReference` | `allowance_number`, `allowance_date`, `invoice_number` |

When a provider needs a field that the caller did not give, the adapter may query the provider for it. If it cannot, it raises `ValidationError` and names the field. It never fills in a guess. If the query itself fails, see the errors below.

**Dates.** An input does not carry the time of the operation itself. The provider records that time. If a provider asks for it, the adapter sends the current time in UTC+8. Names and types follow the MIG:

| Field | Type | MIG |
| --- | --- | --- |
| `invoice_datetime` | `Time`, UTC+8 | `InvoiceDate` and `InvoiceTime` |
| `allowance_date` | `Date` | `AllowanceDate` |
| `cancel_datetime` | `Time`, UTC+8. `nil` when the provider does not return it | `CancelDate` and `CancelTime` |

**Amounts.** Issue and allowance describe their items the same way: `price_mode` says if the item amounts include tax, `tax_type` is the type of the whole document (an item can have its own), and `tax_rate` is the rate of the taxed lines. An allowance takes `tax_type` and `tax_rate` from the input, else from the invoice reference. There is no default. When the invoice has mixed tax, every allowance item needs its own `tax_type`.

The core computes the tax from the items, as `#tax_breakdown` on the input. Only the core computes tax, and adapters read the values they need from the breakdown:

- Each line has `net_amount`, `tax` `gross_amount` and `gross_unit_price`. Line taxes are whole TWD. They are split by the largest remainder: each line takes the whole part of its share, and the units left go to the lines with the largest fractions, later lines first on a tie. Each line tax is the floor or the ceiling of its share, so it has the sign of its amount. A discount line with a negative amount can take a negative tax. No other line tax is negative. `gross_unit_price` comes from the item's `unit_price`, with tax, rounded to 7 decimal places, so `unit price × quantity` can differ from the line amount by the rounding of the line tax. The provider note says how much difference its API allows.
- The totals are `sales_amount` (without tax), `taxable_amount`, `zero_rated_amount`, `tax_free_amount`, `tax_amount` and `total_amount`. The tax is `round(taxable sales × tax_rate)`.
- Zero-rated and tax-free lines have tax `0`.

The caller's `AmountSummary` is optional. Without it, the core fills it from the breakdown by the rules below. A given one is checked against the breakdown. It never tells the core what to compute, and the core never changes the caller's items. An invoice follows F0401: for a consumer, `sales_amount` includes tax and `tax_amount` is `0`, and for a business buyer, `tax_amount` has to be the breakdown's tax. An allowance follows G0401: `sales_amount` excludes tax and `tax_amount` is the breakdown's tax.

**Tax rate.** `tax_rate` is a decimal, for example `0.05`. The core accepts the MIG rates only: `0`, `0.01`, `0.02`, `0.05`, `0.15` and `0.25` `[mig 表 4-18]`. On an issue the lines decide the default, not the header: `0.05` when a line is taxable, else `0`. A special-tax line has no default. A taxable line takes the general rate `0.05` only: the law sets the general rate at 5% to 10% (營業稅法第 10 條), and the other MIG rates are for special tax (第 11 至 13 條). When a provider cannot send a rate, the adapter raises `UnsupportedError`. Each adapter keeps this check, even where the core makes the same one today. If the general rate changes, the core moves first, and a provider may still have 5% only.

**Input checks.** The core checks these before an adapter runs. A value object built with `.new` goes through the same checks as a Hash.

- `ubn` is 8 digits: a company's 統一編號. MIG 表 4-7 allows a BAN of 8 to 10 digits, but the 9- and 10-digit forms are not used for a buyer here. A B2B invoice needs a `ubn`. If the caller sets `category`, it must agree with `ubn`.
- Totals are integers and not negative. Item quantity, price and amount are numbers with at most 7 decimals. An invoice item may be negative, as a discount line. An allowance item may not (MIG 4.1), and its amount is whole TWD (MIG G0401).
- The amounts agree with the items, as described above.
- A mobile barcode is `/` and 7 characters. A citizen certificate is 2 letters and 14 digits. These formats come from the ECPay and ezPay docs: the MIG lists the carrier types only.
- A void reason is 1 to 20 characters. A void allowance reason is optional. The core fills `作廢折讓` when it is missing.
- A donation and a carrier can both be set. The MIG allows it.

**Status.** `QueryInvoiceResult#status` is `nil` when the provider's status cannot be mapped to `InvoiceStatus`. `Provider#query_statuses` lists the statuses that the adapter can return. It is every status by default. An adapter whose provider cannot show some states lists fewer, and returns `nil` for an invoice in any other state. The shared contract holds each adapter to its list: a listed status has to come back, and an unlisted one is `nil`.

**Errors.** Every failure is an `Einvoice::Error`, never a plain Ruby error. The classes fall into two groups:

| Group | Classes | What failed |
| --- | --- | --- |
| The invoice | `ValidationError`, `NotFoundError`, `ConflictError`, `NumberExhaustedError` | The request breaks a rule of the MOF, or the invoice is not in the state it needs. These mean the same at every provider |
| The provider | `AuthError`, `NetworkError`, `ProviderError`, `UnsupportedError` | The account, the connection, the provider's own service, or a feature it lacks |

To pick the class for a provider's error code, ask these questions in order:

1. Is the problem on the provider's side: the account, the connection, its service, or a feature it lacks? Then the class is in the provider group.
2. Can the caller fix it by changing a field of the request? Then it is a `ValidationError`, or an `UnsupportedError` when only this provider refuses the field (see below).
3. If not, the problem is the invoice or allowance that the request names. It is a `NotFoundError` when it does not exist, and a `ConflictError` when it is in the wrong state.

`NumberExhaustedError` is the one case outside these questions: the seller has no invoice numbers left.

- The core checks the MIG rules that hold at every provider, such as the field lengths, so every provider answers them alike. An adapter checks only its provider's own rules.
- An input that the MIG allows but this provider does not take is an `UnsupportedError`, for example a field longer than the provider's own limit, or an item price that must be whole. Another provider may take it. A `ValidationError` means the input breaks a MIG rule, or lacks data that the call needs, so no provider takes it as it is.
- A query that the adapter makes on its own, to fill a missing field, belongs to the provider group. If it fails, the adapter raises `ProviderError` with `Reason::LOOKUP_FAILED`. The message names the field it needed, and `cause` holds the error of the query. So a `NotFoundError` always means that the object of the call itself does not exist, such as the invoice that it names.
- Each provider has its own default class for an error code that we do not know. Section 6.4 gives it, with the evidence.
- When the body is not a provider response, HTTP 5xx and 429 are a `NetworkError`, so the caller can retry. A body that the adapter can read decides the error, whatever the status. ECPay, for example, sends a wrong key as HTTP 500 with a normal envelope. When the headers arrive but the body does not, the `NetworkError` keeps the status, so HTTP 429 is still `RATE_LIMITED`.
- The client rescues only connection errors. A bug in an adapter is not a `NetworkError`.
- `Reason::RETRY_LATER` means the provider says "not now, try later", for example a void before the invoice is uploaded.
- A refused request time is an `AuthError` with `Reason::STALE_TIMESTAMP` at every provider. The caller's server clock is off. The provider checks the request with its time, and a retry fails the same way until the clock is fixed.

**Capabilities.**

- `QUERY_BY_ORDER_ID` means the provider can find an invoice from data that the caller knows, without the invoice number. The caller passes an `InvoiceReference` with `order_id`, and `total_amount` if the provider needs it.
- `CARRIER_VALIDATION` means the adapter implements `Provider#validate_carrier`.

**Connection.** `base_url` must use https. Only localhost may use http. It must not carry a user or password, because `inspect` shows it. It must not carry a query or a fragment either, because the client appends its path. `spec/support/shared_examples/provider_client.rb` checks these rules and the error rules above for every client.

## Sources and trust

Every fact in a note has a source tag. The tag tells you how much to trust the fact. Each note lists its tags at the top.

| Kind of source | Example tags | Trust |
| --- | --- | --- |
| Provider docs | `[doc]`, or one short tag per document, for example `[inv]` | documented: the provider says it, nobody checked it live |
| Our live runs and recorded responses | `[live]` | verified: we saw it. The note says when |
| Code that runs in production, or a production report | `[prod]` | verified in production |
| Our 2.x adapter code | `[code]` | what our adapter does. Not proof of what the API does |
| The 1.x client code | `[1x-code]` | what the old client does. It ran in production for years |
| The MOF standard | `[mig 表 x-y]` | the standard. See the MIG note |
| Wire fixtures of another SDK, run by its authors | `[fixture]` | verified by them. The note says when and where |

Two more marks have no tag:

- **(inferred)**: we worked it out from other facts. The text says from which ones. It is a claim about the provider.
- **unknown**: we do not know. It goes into the open questions.

Section 4 and the class columns in 6.4 are not facts about the provider. They are the mapping that the adapter follows: which field to send, which error class to raise. Write them from the provider docs and the unified model, before the adapter. When an adapter has to differ, change the note in the same pull request.

`[doc]` always means the provider's own docs. Our own old summaries get a different tag.

When a live run shows that a provider doc is wrong, keep both. Write what the doc says, then what the API really does.

## Provider note layout

Each provider note uses these sections, in this order. A section can be short, but do not drop it.

### 1. Status and sources

- Which API, which version, and if the 2.x line has an adapter for it.
- One line on how far to trust the note: is there an adapter, and was anything verified live.
- Who owns the docs, with a link, and a line that says the note is our summary.
- The source table: tag, source, date, what it gives.
- How to check for updates: a change log page, a version number, or a file date.

### 2. Connection

Hosts, credentials, test accounts, signing or encryption, and the request and response envelopes. Give one real or documented example of a full request and a full response, with the payload shown both before and after encryption if that helps.

**Limits of the API.** Say what the API does not protect, so users know what to guard: for example no signature on responses, credentials in the URL, or a fixed IV.

**Official test vectors.** List every sample in the docs that gives both the inputs and the output of a signature, an encryption or a check code: the key, the input, and the expected result. Say which spec uses it. If the docs have none, say so. A test vector checks the wire format without a test account, so look through the appendices for one before you write the adapter.

### 3. Operations

The endpoints. Give details only for the endpoints that the five unified operations use. List the others in one table, one line each, so an adapter can reach them through `raw`.

### 4. Mapping to the unified API

This is the main section. It holds every decision an adapter must make. Use tables, not prose, where you can.

- **4.1 Operations.** One row per unified operation: the endpoint, the reference fields it needs, and anything else the caller must send in `provider_options`.
- **4.2 Fields.** One table per operation, for the request and for the result: unified field, provider field, rule or default. Say which unified fields are not sent, and which result fields the adapter fills itself. Dates and references follow [the unified model](#the-unified-model).
- **4.3 Amounts and tax.** How `AmountSummary` and item amounts map to the provider totals, for invoices and allowances. Say if amounts include tax, who computes the tax, and how rounding works.
- **4.4 Status.** Provider status values and the unified `InvoiceStatus` for each.
- **4.5 Timing.** Deadlines and delays: upload time, void deadline, when a new invoice can be voided.
- **4.6 Capabilities.** One row for each flag in `Capability::ALL`: does the API support it, does the adapter declare it, and under what conditions.
- **4.7 Against the MIG.** Where the provider is stricter or looser than the MIG, or differs from it.
- **4.8 Contract and live tests.** Anything that changes how the shared contract (`spec/support/shared_examples/invoice_provider.rb`) or a live spec runs against this provider: the sandbox, number formats, inputs the contract does not send, and steps that cannot run in a test.

### 5. Field reference

Request and response fields for the endpoints in 4.1, with their rules. "M" means required, "O" means optional. Put conditions in the rule, for example "M when `Print` is `1`".

### 6. Codes

Enum values and error codes. Error code tables have these columns: code, meaning, unified error class, `Reason`, source. Leave the class empty when we have not decided.

### 7. Open questions

Everything marked unknown, in one list.

## Standard note layout

A standard, such as the MIG, is not an API. Its note has:

1. **Status and sources.** As for a provider note.
2. **Content.** The messages or data, split into files when the note grows long.
3. **Mapping to the unified API.** What the standard tells us about the unified model.
4. **Open questions.**

## API versions

A provider can have more than one API version in use at the same time. Each version gets its own note, named after the version, for example `tradevan/defaultapi.md`. A newer version does not replace the older note while people still use the older API.
