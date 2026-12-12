# Einvoice

[English](README.md) | 繁體中文

> 本文譯自英文版。兩者不一致時，以英文版為準。

[![Build Status](https://github.com/abookyun/einvoice/actions/workflows/build.yml/badge.svg)](https://github.com/abookyun/einvoice/actions/workflows/build.yml) [![codecov](https://codecov.io/github/abookyun/einvoice/graph/badge.svg?token=yxJNmXiUyp)](https://codecov.io/github/abookyun/einvoice)

支援多家加值中心的**台灣電子發票 SDK**。每一家加值中心都遵循財政部同一份標準 MIG 4.1，差別只在傳輸格式：欄位名稱、簽章、封包結構。所以這個 gem 只定義一次五個操作：開立（issue）、作廢（void）、折讓（allowance）、作廢折讓（void allowance）、查詢（query）。你的程式碼透過 unified 型別呼叫 `Einvoice::Provider`，每一家加值中心是它背後的一個 adapter。要換到另一家加值中心，第一步是換 constructor，不用改業務程式碼。

各家能做的事仍然不同。每個 adapter 會透過 capabilities、`query_statuses` 和 `UnsupportedError` 說明這些差異，所以你可以在換之前先檢查。

> **2.0 是全新改寫的版本，1.x 已經進入維護模式。** 1.x 是只支援關貿（Tradevan）一家的 client，API 也不一樣。如果你依賴 1.x，請鎖定 `~> 1.4`。1.x 會在 [`1-x-stable`](https://github.com/abookyun/einvoice/tree/1-x-stable) branch 繼續維護。2.0 和 1.x 不相容。要升級到 2.0，請見[從 1.x 升級到 2.0](docs/upgrading-to-2.0.zh-TW.md)。所有的變更列在 [changelog](CHANGELOG.md)。

## 各家加值中心一覽

| | ECPay 綠界 | Amego 光貿 | ezPay 簡單行動支付 | 關貿 Tradevan DEFAULTAPI |
| --- | --- | --- | --- | --- |
| 狀態 | 已對 ECPay 公開的 stage 驗證 | 已對 Amego 公開的測試帳號驗證 | 實驗性質：依 ezPay 手冊寫成，沒有對 ezPay 執行過 | 實驗性質：從 1.x client 移植，沒有對 live API 執行過 |
| B2B（`B2B`） | 支援 | 支援 | 支援 | 支援 |
| 混合稅率（`MIXED_TAX`） | 支援 | 支援 | 只限 B2C | 不支援 |
| 特種稅額 | 支援 | 不支援 | 不支援 | 不支援 |
| 用訂單編號查詢（`QUERY_BY_ORDER_ID`） | 支援 | 支援 | 不支援 | 不支援 |
| 載具驗證（`CARRIER_VALIDATION`） | 只限手機條碼 | 只限手機條碼 | 不支援 | 不支援 |
| 外幣（`FOREIGN_CURRENCY`） | 不支援 | 不支援 | 不支援 | 不支援 |
| `query_statuses` | 全部 | 全部 | `:voided` | `:allowance` |

四家都提供五個操作。「不支援」的功能會丟出 `UnsupportedError`。各家的傳輸格式和測試帳號比較，見[加值中心筆記](docs/providers/README.zh-TW.md)。

其他加值中心之後可能會加入。大部分加值中心的文件比較不完整，也沒有公開的測試環境。所以只依文件寫出來的 adapter，在正式上線使用之前，會有一些不確定性。

## 安裝

2.0 還在 beta 階段，API 在 2.0.0 之前仍可能改變。需要 Ruby 3.3 以上。請鎖定確切的版本：

```ruby
gem "einvoice", "2.0.0.beta2"
```

如果想追蹤最新的進度，可以改從 `main` 安裝：

```ruby
gem "einvoice", git: "https://github.com/abookyun/einvoice", branch: "main"
```

從 2.0.0 開始，這個 gem 遵循 [Semantic Versioning](https://semver.org/)，但有三個例外：

- 實驗性質的 adapter（ezPay 和關貿）可能在 minor 版本改變。還沒有人對這兩家的真實環境執行過，所以第一次實際執行時，可能需要修改。
- `tax_breakdown` 可能在 minor 版本新增或修改欄位。adapter 會讀取它，新的加值中心可能需要更多資料。
- 為了讓輸入符合 MIG 而新增的檢查，屬於修正錯誤，不算破壞相容性。違反 MIG 的輸入就是錯誤的申報，即使加值中心接受它也一樣。

`require "einvoice"` 只會載入 core 和 `MockProvider`。請 require 你使用的加值中心，只有它會被載入：

```ruby
require "einvoice/ecpay"  # or einvoice/amego, einvoice/ezpay, einvoice/tradevan
require "einvoice/mof"    # the 財政部 lookups, if you use them
```

## 使用方式

### 開立、查詢、作廢

請依賴 `Einvoice::Provider` contract，不要依賴特定的 adapter。每個 provider 都是各自建立的實例，沒有全域設定。所以多商家的應用程式只要為每一組帳號各建立一個 provider。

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
found.status            # => :issued，加值中心分辨不出時為 nil
provider.query_statuses # => [:issued, :voided, :allowance]

provider.void(invoice: issued.reference, reason: "客戶取消")
```

輸入可以直接傳一般的 Hash，key 用字串或 symbol 都可以。列舉欄位可以傳 symbol（`:taxable`），也可以傳傳輸格式的字串（`"TAXABLE"`）。在送出任何網路請求之前，core 會依 MIG 檢查輸入，並轉換成不可變的 value object。輸入錯誤時，丟出 `Einvoice::ValidationError`。用 `.new` 自己建立的 value object 也會經過同樣的檢查。規則列在[輸入規則](#輸入規則)。

### Reference

`issued.reference` 是一個 `InvoiceReference`。之後作廢這張發票、開折讓或查詢時，加值中心需要的資料都在裡面：

- 號碼、`invoice_datetime`、`random_code`、`order_id`、`total_amount`、`buyer_ubn`、`buyer_name`
- `tax_type` 和 `tax_rate`，開折讓時會用到

請把它和訂單一起存起來，之後再傳回來：

```ruby
stored = issued.reference.to_h                # save this with your order
provider.void(invoice: stored, reason: "客戶取消")
```

- `to_h` 只包含 JSON 安全的值，可以直接存進 JSON 欄位。`invoice_datetime` 是 UTC+8 的 ISO 8601 字串。
- 存起來的時間必須帶時區。`"2026-08-01 10:00"` 會被拒絕，避免被當成錯的時區。只有日期時，例如 `"2026-08-01"`，視為台北的當天。
- 也可以直接傳 `InvoiceReference` 本身。
- 也可以只傳發票號碼。加值中心需要更多資料時，會丟出 `ValidationError`，並說明缺少哪個欄位。
- 沒有發票號碼時，可以用 `invoice: { order_id: "ORDER_1" }` 查詢。加值中心必須宣告 `QUERY_BY_ORDER_ID`。
- `void_allowance` 收 `allowance:`。請傳 `AllowanceResult#reference` 回傳的 `AllowanceReference`。

### 金額與稅額

稅額由 core 依品項計算：

- `price_mode` 說明品項金額是否含稅。
- `tax_type` 是整張發票的課稅別。品項可以有自己的課稅別。
- `tax_rate` 是稅率。

計算結果是 `input.tax_breakdown`：每一列的未稅金額、稅額、含稅金額，以及 MIG 的各項合計。adapter 讀取它，不自己計算稅額。core 不會改動你的品項。

品項的課稅別不同時，就是混合稅率發票，不用另外指定。不支援 `MIXED_TAX` 的加值中心會丟出 `UnsupportedError`。

`amount` 是選填。沒給時，core 從計算結果填入。有給時，core 會拿它和計算結果核對，所以你的合計不會和品項對不上。發票照 F0401：買方是消費者時，稅額含在 `sales_amount` 裡。買方是營業人時，`tax_amount` 是 `round(應稅銷售額 × tax_rate)`：

```ruby
amount: { sales_amount: 100, tax_amount: 0, total_amount: 100 }  # 含稅 100，開給消費者（B2C）
amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }   # 含稅 100，開給營業人（B2B）
```

折讓照 G0401：`sales_amount` 不含稅，買方是消費者時也一樣。折讓的 `tax_type` 和 `tax_rate` 從發票的 reference 取得，所以傳 `issued.reference` 即可，也可以自己給。沒有預設值，所以零稅率的發票不會被折讓出 5% 的稅。原發票是混合稅率時，每個品項都要給 `tax_type`。

```ruby
provider.allowance(
  invoice: issued.reference, allowance_id: "AL_1", price_mode: "TAX_INCLUSIVE",
  items: [{ description: "退貨", quantity: 1, unit_price: 100, amount: 100 }],
  amount: { sales_amount: 95, tax_amount: 5, total_amount: 100 }
)
```

### 錯誤

每一種失敗都是 `Einvoice::Error` 的子類別，包含：

- 固定不變的 `#code`
- 加值中心原始的 `#raw_code` 和 `#raw_message`
- 選填的 `#reason`，說明接下來該怎麼處理
- `#group`，說明是哪一方失敗：`:invoice`（請求違反財政部的規則，或發票的狀態不對）或 `:provider`（帳號、連線，或加值中心自己的服務）

可以只 rescue 特定類別，也可以一次 rescue 全部：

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

錯誤類別說明下一步該怎麼做，每一家加值中心都一樣：

- `ValidationError`：輸入違反 MIG 的規則，任何加值中心都不會接受。請修正輸入。
- `UnsupportedError`：這家加值中心不接受這個輸入，或沒有這項功能。別家可能接受。
- `NetworkError`：請求可能沒有送到加值中心。可以重試，見下表。
- 任何類別帶有 `reason: :rate_limited`：加值中心要求你放慢速度。請稍後重試。
- `ConflictError` 帶有 `reason: :retry_later`：加值中心還在處理這張發票。請稍後再試。

逾時之後，第一次的請求可能已經成功：

| 操作 | 可以重試嗎 | 怎麼知道第一次已經成功 |
| --- | --- | --- |
| `issue` | 可以，用同一個 `order_id` | `ConflictError`，`reason` 為 `:duplicate_order` |
| `void`、`void_allowance` | 可以。同一張不會被作廢兩次 | `ConflictError`，`reason` 為 `:already_voided` |
| Amego 的 `allowance` | 可以，用同一個 `allowance_id` | Amego 會拒絕重複的折讓，`reason` 為 `:duplicate_allowance` |
| ECPay 或 ezPay 的 `allowance` | 先確認 | 折讓單號由加值中心配發，所以 adapter 找不到已經成功的那張。請到加值中心的後台確認 |
| 關貿的 `allowance` | 先確認 | 關貿會使用 `allowance_id`，但還沒有人確認過它會不會拒絕重複的折讓 |

### 帳號金鑰與買方資料

- 結果物件的 `inspect`、`to_s` 和 `pp` 會把 `raw` 顯示成 `[FILTERED]`，因為 `raw` 是加值中心的回應，裡面有買方的資料。需要時，請直接讀 `#raw`。
- `Buyer` 的姓名、email、地址和電話也會顯示成 `[FILTERED]`，不論它在哪個輸入或結果裡。`ubn` 照常顯示。`InvoiceReference` 和 `IssueInvoiceResult` 也會在 `inspect`、`to_s` 和 `pp` 把 `buyer_name` 顯示成 `[FILTERED]`。
- 對所有輸入、結果和 reference 來說，`to_h` 和欄位值本身都保存發票資料，包含個人資料；如何儲存或傳遞由呼叫端自行決定。
- adapter 的 client 會把金鑰顯示成 `[FILTERED]`。
- `base_url` 必須使用 https。只有 localhost 可以用 http，方便測試。網址裡不能有帳號、密碼、查詢字串或 fragment。

### Capabilities

每個 provider 會宣告自己支援哪些功能。請先檢查功能是否支援，不要等到請求失敗才發現。

```ruby
provider.supports?(Einvoice::Capability::FOREIGN_CURRENCY)  # => true / false
provider.assert_supports!(Einvoice::Capability::B2B)        # raises UnsupportedError if absent
provider.query_statuses                                     # => the statuses that query can return
```

各家宣告了哪些功能，見[各家加值中心一覽](#各家加值中心一覽)。

## 各家加值中心的說明

上面的用法在每一家都一樣。`issue`、`void`、`allowance`、`void_allowance`、`query` 收一樣的 unified 輸入，也回傳一樣的 value 型別。下面只列出各家不同的地方。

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

沒有帳號也可以試用。請用 ECPay 公開的測試帳號。這組帳號由所有開發者共用，不要用在任何正式的資料上：

```ruby
provider = Einvoice::ECPay::Provider.new(**Einvoice::ECPay::SANDBOX)
```

- **紙本或電子由 adapter 判斷。** 有載具或捐贈的發票是電子發票（`Print=0`），其他的都會列印。列印時 ECPay 要求買方名稱、地址，以及 email 或電話。
- **作廢、折讓、用號碼查詢都需要發票的開立日期**，從 `invoice.invoice_datetime` 取得。如果 reference 沒有日期但有 `order_id`，查詢改用訂單編號，作廢和折讓會先查詢補上日期。查詢失敗時丟出 `ProviderError`，`reason` 是 `:lookup_failed`。只有號碼是不夠的。
- **作廢折讓需要發票號碼**，所以請傳 `AllowanceReference`，不要只傳折讓單號。
- **載具驗證**：`validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` 會向 ECPay 查詢手機條碼是否已註冊。`validate_love_code("168001")` 和 `love_code_organ_name("168001")` 檢查愛心碼。這些方法會詢問 ECPay，所以需要這個 adapter 和它的帳號。`Einvoice::MOF::DonationCodes`（[見下方](#財政部查詢)）直接向財政部檢查愛心碼，兩者都不需要。
- **其他功能**：ECPay 另外有大約 25 個 B2C endpoint，例如延遲開立、字軌設定、列印、通知。請用 `provider.raw(path, payload)` 呼叫。它會處理封包、加密和錯誤對應。
- 細節和待解問題見 [`docs/providers/ecpay/b2c.zh-TW.md`](docs/providers/ecpay/b2c.zh-TW.md)。

### Amego 光貿

```ruby
require "einvoice/amego"

provider = Einvoice::Amego::Provider.new(
  ban: "...",               # the seller's 統一編號
  app_key: "...",           # from Amego support, server-side only
  mode: :production         # :test (default) accepts only the shared test account
)
```

沒有帳號也可以試用。請用 Amego 公開的測試帳號。這組帳號由所有開發者共用，不要用在任何正式的資料上：

```ruby
provider = Einvoice::Amego::Provider.new(**Einvoice::Amego::SANDBOX)
```

Amego 的測試和正式環境用同一個主機，由帳號決定是哪一個環境，所以 `mode:` 改為檢查 BAN：`:test`（預設）只接受共用的測試帳號，`:production` 會拒絕它。`base_url:` 不影響這個檢查，所以真的 BAN 經過 proxy 時，仍然要傳 `mode: :production`。`mode:` 要依應用程式的執行環境決定，不要從 BAN 推導，否則這個檢查永遠會通過。設定表單可用 `Einvoice::Amego.sandbox?(ban:)` 檢查使用者輸入的 BAN。

- **發票號碼由 Amego 配發**（自動配號）。可用 `provider.remaining_numbers` 查詢當期剩餘張數。
- **時間差限制。** Amego 要求請求時間與伺服器誤差在 ±60 秒內，可用 `provider.server_time` 取得伺服器時間。如果主機時間不準，建立 provider 時傳入 `clock: -> { Time.now + offset }`。
- **作廢會進入佇列。** Amego 會馬上接受作廢，但作廢後馬上查詢，結果仍可能是已開立。
- **折讓需要原發票的買方資料和日期。** `issue` 或 `query` 回傳的 reference 已經帶有 `invoice_datetime`、`buyer_ubn` 和 `buyer_name`，所以不需要額外查詢。請用 `to_h` 存下 reference，之後原樣傳回。如果少了名稱或日期，adapter 會查詢原發票；超過 180 天時，改用發票日期查 `invoice_list`。折讓日期是今天（Asia/Taipei）。
- **折讓單號由你指定。** `allowance_id` 會當成 Amego 的 `AllowanceNumber` 送出：最多 16 字元，同一帳號內不能重複。
- **載具驗證**：`validate_carrier({ type: "MOBILE_BARCODE", code: "/ABC1234" })` 會向 Amego 查詢手機條碼是否已註冊。愛心碼請用 `Einvoice::MOF::DonationCodes`（[見下方](#財政部查詢)）。
- **其他功能**：其他 endpoint 請用 `provider.raw(path, payload)` 呼叫。筆記的第 3 節列出了這些 endpoint。`/json/time` 是 `GET`，請改用 `server_time`。
- 細節和待解問題見 [`docs/providers/amego/api.zh-TW.md`](docs/providers/amego/api.zh-TW.md)。

### ezPay 簡單行動支付（實驗性質）

```ruby
require "einvoice/ezpay"

provider = Einvoice::EzPay::Provider.new(
  merchant_id: "...",               # 商店代號
  hash_key: "...", hash_iv: "...",  # 32 and 16 bytes, server-side only
  mode: :test                       # or :production
)
```

- **實驗性質。** ezPay 沒有共用的測試帳號，也沒有人對 ezPay 執行過這個 adapter。它的加密和 `CheckCode` 和 ezPay 手冊的範例逐 byte 吻合。請先用你自己的測試商店測試，再正式使用。
- **查詢需要隨機碼。** `issue` 或 `query` 回傳的 reference 裡有隨機碼。
- **折讓需要原發票的訂單編號。** reference 裡有訂單編號。沒有時，adapter 會先用發票號碼查詢。折讓單號由 ezPay 配發，所以 adapter 不會送出 `allowance_id`。折讓日期是今天（Asia/Taipei）。
- **查詢分不出有沒有折讓。** ezPay 只說明發票是否已作廢。未作廢的發票，查詢結果的狀態是 `nil`。
- **作廢要等上傳之後。** ezPay 在隔天早上上傳前一天的發票，上傳前不能作廢。
- **價格依發票類別決定。** ezPay 要求 B2C 價格含稅，B2B 價格未稅。adapter 從 core 的計算結果取得價格，所以任何 `price_mode` 都可以。品項數量和單價必須是整數。
- **其他功能**：`provider.raw(path, version, fields)`，例如 `provider.raw("/Api/invoice_touch_issue", "1.0", { ... })`。
- 細節和待解問題見 [`docs/providers/ezpay/invoice.zh-TW.md`](docs/providers/ezpay/invoice.zh-TW.md)。

### 關貿 Tradevan（DEFAULTAPI，實驗性質）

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

- **實驗性質。** 這個 adapter 依據 1.x client、它的 validator 和 README 範例移植而來。關貿沒有公開 API 文件，也沒有人對 live API 執行過這個 adapter。請先用你自己的帳號測試，再正式使用。1.x client 繼續留在 `1-x-stable`。
- **作廢和折讓需要原發票的 `saleIdentifier`。** DEFAULTAPI 用它識別發票。adapter 先從 `provider_options: { sale_identifier: }` 取得，1.x client 開立的發票請用這個方式。沒有時，用 reference 的訂單編號組出，再沒有就用發票號碼查詢。折讓另外需要原發票日期，從 reference 或同一次查詢取得。`issue` 回傳的 reference 都有這些值。
- **折讓需要課稅別和稅率**，而且在查詢之前就要有。`issue` 或 `query` 回傳的 reference 都有。只有發票號碼時，請在折讓的輸入中傳入 `tax_type:`，有應稅品項時也要傳入 `tax_rate:`。
- **查詢結果的 `status` 常常是 `nil`。** 沒有人知道 DEFAULTAPI 狀態代碼的意思，所以 adapter 不猜。發票有折讓時 `status` 為 `:allowance`，其他情況為 `nil`。原始代碼在 `result.raw["status"]`。
- **送出的價格含稅。** adapter 從 core 的計算結果取得價格，所以任何 `price_mode` 都可以。折讓的回應沒有日期時，折讓日期是今天（Asia/Taipei）。
- **其他功能**：其他 DEFAULTAPI endpoint 請用 `provider.raw(path, params)` 呼叫，例如 `provider.raw("get/getInvoiceMarkInfo", { ... })`。
- 細節和待解問題見 [`docs/providers/tradevan/defaultapi.zh-TW.md`](docs/providers/tradevan/defaultapi.zh-TW.md)。

## 輸入規則

core 在送出任何請求之前檢查這些規則，所以每一家加值中心的回答都一樣。違反規則時，丟出 `ValidationError`。

- 買方的 `ubn` 是 8 位數字，也就是企業的統一編號。B2B 發票一定要有統一編號；明確指定 `category` 時，必須和統一編號一致。
- 總計是整數，而且不能是負數。品項的數量、單價、金額是數字，最多 7 位小數。發票的品項可以是負數，作為折扣列。折讓的品項不能是負數（MIG 4.1），金額必須是整數（MIG G0401）。
- 數字可以是 `Integer`、`BigDecimal`、`Rational`、`Float`，或數字字串，例如 `"100"` 或 `"0.05"`。`Float` 依它最短的文字形式讀取，所以 `0.1` 還是 `0.1`。
- 手機條碼是 `/` 加 7 個字元。自然人憑證是 2 個英文字母加 14 個數字。這些格式來自加值中心的文件，因為 MIG 只列出載具類別。愛心碼是 3 到 7 位數字。MIG 在這個欄位也接受受捐贈單位的統一編號，但交易當下買方給的是愛心碼，所以 core 只接受愛心碼。
- `tax_rate` 是小數，例如 `0.05`，而且必須是 MIG 規定的稅率。開立時的預設值由品項決定，不看表頭：有應稅品項時是 `0.05`，否則是 `0`。有特種稅額品項時一定要給。應稅品項只能用一般稅率 `0.05`（營業稅法第 10 條），其他稅率屬於特種稅額。
- 零稅率發票必須給 `customs_clearance_mark`，值是 `"1"` 或 `"2"`，對應 MIG 的 CustomsClearanceMark。也必須給 `zero_tax_rate_reason`，值是 `"71"` 到 `"79"`，對應 MIG 的 ZeroTaxRateReason。
- 金額必須和品項一致（見[金額與稅額](#金額與稅額)）。
- MIG 的欄位長度：`remark` 200、買方 `name` 60、`address` 100、`email` 400、`phone` 26、載具 `code` 400、品項 `description` 500、`unit` 6、`remark` 120。消費者的名稱不能是 `0` 到 `0000`，載具號碼的開頭和結尾不能有空白。加值中心自己的上限比較短時，丟出 `UnsupportedError`。
- 作廢原因最多 20 個字。作廢折讓的原因沒給時，預設是 `作廢折讓`。

每條規則的說明和出處，見 [unified model](docs/providers/README.zh-TW.md#unified-model)。

## 財政部查詢

直接使用財政部公開服務的 client。它們不開立任何東西，也不需要帳號，所以不論你用哪一家加值中心都可以用，甚至還沒選定加值中心時也可以用。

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

`Input` **刻意不**呼叫這個 client。`Input` 的檢查在本地端執行，而開立發票絕對不能依賴第三方服務是否連得上。`Input` 只檢查愛心碼的格式。這個愛心碼是否已經*登記*，請在適合的時候自己查詢：可以在下訂單時查，也可以在啟動時用 `#all` 抓一次完整清單，之後在本地端檢查。

這份資料集目前不需要帳號。但是它公開的 OpenAPI 文件宣告了 `api_key` 和 `oauth2` 兩種驗證方式。所以如果收到 401 或 403，client 會丟出 `Einvoice::AuthError` 並說明原因，不會變成難以理解的解析錯誤。

## 開發

```bash
bin/setup          # install dependencies
bundle exec rspec  # run the specs
bundle exec rake   # default task: rspec
```

`spec/support/shared_examples/` 裡的 shared examples 是可以執行的 contract。每個 adapter 都要執行 `"an invoice provider"`，每個 adapter 的 client 都要執行 `"a provider client"`。所以新的 adapter 只要引用它們，就能證明自己遵守 unified model。新的 adapter 也要有自己的入口檔 `lib/einvoice/<name>.rb`，在裡面 require `einvoice`。`lib/einvoice.rb` 不載入它，`spec/spec_helper.rb` 會載入它。

要寫新的 adapter，請從 [`docs/providers/`](docs/providers/README.zh-TW.md) 的加值中心筆記開始。閱讀順序：

1. 財政部 MIG 筆記：所有加值中心都遵循的標準
2. ECPay 筆記：第一個 adapter，可以看筆記怎麼對應到程式碼
3. 你要做的那一家的筆記
4. 上面提到的 shared examples

ECPay adapter 的測試分成三層，其中兩層在 CI 中離線執行：

1. **用模擬傳輸格式的 fake 跑 contract。** shared examples 透過一個在同一個 process 中執行的 fake 來跑。這個 fake 實作真正的協定：AES 封包、PHP URL encoding，以及 ECPay 自己的 RtnCode。所以只有加密和欄位對應都正確時，請求才會通過。fake 會保留狀態，所以 contract 可以依序執行開立、折讓、作廢。
2. **錄製的真實回應（VCR）。** `spec/einvoice/ecpay/recorded_spec.rb` 重播從 ECPay stage host 錄下來的 cassette。所以測試用到的欄位名稱、值的型別和錯誤代碼，都是 ECPay 實際回傳的，不是我們對文件的解讀。要重新錄製，請先調高該 spec 裡的 epoch，再用 `VCR_RECORD=1` 執行。cassette 只會包含測試環境的流量。
3. **選擇性執行的 live API 測試。** 用來確認前兩層沒有偏離真實的 API：

   ```bash
   ECPAY_LIVE=1 bundle exec rspec spec/einvoice/ecpay/live_spec.rb
   ```

   預設使用公開的測試帳號，所以不需要任何設定。如果要改用你自己的 stage 帳號，請設定 `ECPAY_MERCHANT_ID`、`ECPAY_HASH_KEY`、`ECPAY_HASH_IV`。這層不在 CI 中執行，因為它需要網路，而且測試帳號是共用的。

Amego 也有 live 測試，使用 Amego 公開的測試帳號：

```bash
AMEGO_LIVE=1 bundle exec rspec spec/einvoice/amego/live_spec.rb
```

## 授權

本 gem 以 [MIT 授權](http://opensource.org/licenses/MIT)開放原始碼。
