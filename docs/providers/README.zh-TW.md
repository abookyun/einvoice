# 加值中心參考筆記

[English](README.md) | 繁體中文

> 本文譯自英文版。兩者不一致時，以英文版為準。

這些筆記是給開發或維護 adapter 的人看的，不是使用者文件。

每一家加值中心公開 API 的方式都不一樣。有些公開完整的文件，有些只把 PDF 寄給客戶，有些什麼都不公開。我們讀過加值中心提供的資料後，把 adapter 開發需要的部分寫下來，每一家都用同一種格式。

加值中心的文件屬於該加值中心。我們只附上連結，不把他們的原文複製進這個 repository。每一份筆記都是我們自己的整理。

## 財政部規格

所有加值中心都依照 MIG 的格式，把發票送到財政部。所以當某一家的文件寫得不清楚，或兩家的說法不一致時，以 MIG 為準。請先讀 MIG。

| 規格 | 版本 | 筆記 |
| --- | --- | --- |
| MIG 電子發票資料交換標準訊息建置指引 | 4.1 | [mof/mig-4.1/](mof/mig-4.1/README.zh-TW.md) |

財政部另外提供開放資料 API。`Einvoice::MOF::DonationCodes` 用它來檢查捐贈碼：[mof/ods-api.zh-TW.md](mof/ods-api.zh-TW.md)。

## 加值中心

| 加值中心 | API | 2.x 的 adapter | 筆記 |
| --- | --- | --- | --- |
| Amego 光貿 | 電子發票 API | `Einvoice::Amego::Provider` | [amego/api.zh-TW.md](amego/api.zh-TW.md) |
| ECPay 綠界 | B2C 電子發票 API | `Einvoice::ECPay::Provider` | [ecpay/b2c.zh-TW.md](ecpay/b2c.zh-TW.md) |
| ezPay 簡單行動支付 | 電子發票 API (EZP_INVI 1.2.2) | `Einvoice::EzPay::Provider`（實驗性質） | [ezpay/invoice.zh-TW.md](ezpay/invoice.zh-TW.md) |
| Tradevan 關貿 | DEFAULTAPI | `Einvoice::Tradevan::DefaultAPI::Provider`（實驗性質） | [tradevan/defaultapi.zh-TW.md](tradevan/defaultapi.zh-TW.md) |

### 四家比較

細節和來源見各份筆記。

| | ECPay | Amego | ezPay | 關貿 DEFAULTAPI |
| --- | --- | --- | --- | --- |
| 驗證程度 | 已有 adapter。已錄製 stage 的實際執行（2026-08） | 已有 adapter。live spec 在測試帳號上通過（2026-10） | 實驗性質的 adapter。加密和手冊範例吻合。沒有 live 執行過 | 實驗性質的 adapter，只對我們的 fake 測試過。1.x 程式碼在正式環境使用中。目前沒有帳號 |
| 請求格式 | JSON，`Data` 用 AES-128-CBC 加密 | 表單，`data` 放 JSON，MD5 `sign` | 表單，query string 用 AES-256-CBC 加密（十六進位） | query 參數 `v`，AES-128-CBC 補零，兩把金鑰 |
| 測試帳號 | 公開、共用 | 公開、共用 | 自己開測試商店 | 沒有。主機未知 |
| 作廢需要 | 號碼、發票日期、原因（最多 20） | 號碼。原因選填 | 號碼、原因（最多 6 個中文字） | 號碼、訂單編號（`saleIdentifier`） |
| 作廢時機 | 可以立即作廢 | 進入佇列，可能還沒完成 | 隔天上傳之後才能作廢 | 未知 |
| 折讓金額 | 含稅 | 未稅，每個品項另有稅額 | 都可以 | 表頭三個都有：未稅、稅額、含稅 |
| 折讓單號 | ECPay 指定 | 賣方指定 | ezPay 指定 | 未知 |
| 用號碼查詢還需要 | 發票日期 | 不需要（限 180 天內） | 隨機碼 | 不需要 |

## unified model

每份筆記的第 4 節，都是把加值中心對應到下面這些規則。core 的型別也照這些規則定義。

**Reference。** 作廢、折讓、查詢收 `invoice:`，可以是 `InvoiceReference`，也可以只是發票號碼。作廢折讓收 `allowance:`，可以是 `AllowanceReference`，也可以只是折讓單號。開立、查詢、折讓的結果都用 `#reference` 回傳 reference。reference 裡放的是加值中心會要求、關於既有文件的資料：

| Reference | 欄位 |
| --- | --- |
| `InvoiceReference` | `number`、`invoice_datetime`、`random_code`、`order_id`、`total_amount`、`buyer_ubn`（消費者為 `nil`）、`buyer_name`（開立時送出的買方名稱）、`tax_type`（品項稅別不同時為 `:mixed`）、`tax_rate` |
| `AllowanceReference` | `allowance_number`、`allowance_date`、`invoice_number` |

加值中心需要某個欄位、呼叫端卻沒有給時，adapter 可以向加值中心查詢補上。補不到就丟出 `ValidationError`，並說明缺少哪個欄位。adapter 絕不用猜的值補上。查詢本身失敗時，見下方的錯誤。

**日期。** Input 不帶「這次操作本身的時間」。這個時間由加值中心記錄。如果加值中心要求送出，adapter 就送出當下的時間（UTC+8）。名稱和型別照 MIG：

| 欄位 | 型別 | MIG |
| --- | --- | --- |
| `invoice_datetime` | `Time`，UTC+8 | `InvoiceDate` 和 `InvoiceTime` |
| `allowance_date` | `Date` | `AllowanceDate` |
| `cancel_datetime` | `Time`，UTC+8。加值中心沒有回傳時為 `nil` | `CancelDate` 和 `CancelTime` |

**金額。** 開立和折讓用同一種方式描述品項：`price_mode` 說明品項金額是否含稅，`tax_type` 是整張的稅別（品項可以有自己的），`tax_rate` 是應稅品項的稅率。折讓的 `tax_type` 和 `tax_rate` 從 input 取得，沒有時從發票的 reference 取得，沒有預設值。原發票是混合稅時，每個折讓品項都必須帶自己的 `tax_type`。

core 依品項算出稅額，也就是 input 的 `#tax_breakdown`。只有 core 計算稅額，adapter 從明細讀取需要的值：

- 每一列有 `net_amount`、`tax`、`gross_amount` 和 `gross_unit_price`。每一列的稅額是整數，用最大餘數法分配：每列先取應分稅額的整數部分，剩下的稅額依小數部分由大到小補上，同分時先補後面的列。每列稅額是應分稅額的無條件捨去或無條件進位，所以正負號和該列金額相同。金額為負數的折扣列，稅額可能是負數。其他列的稅額都不會是負數。`gross_unit_price` 由品項的 `unit_price` 算出，含稅，四捨五入到 7 位小數，所以「單價 × 數量」和該列金額可能差一點，差距來自該列稅額的四捨五入。各家 note 寫明它的 API 容許多少差距。
- 合計有 `sales_amount`（未稅）、`taxable_amount`、`zero_rated_amount`、`tax_free_amount`、`tax_amount` 和 `total_amount`。稅額是 `round(應稅銷售額 × tax_rate)`。
- 零稅率和免稅的品項稅額為 `0`。

呼叫端的 `AmountSummary` 是選填。沒給時，core 依下面的規則從明細填入。有給時，拿來和明細核對，不會用來指示 core 怎麼算，core 也不會改動呼叫端的品項。發票照 F0401：買方是消費者時，`sales_amount` 含稅，`tax_amount` 為 `0`；買方是營業人時，`tax_amount` 必須等於明細的稅額。折讓照 G0401：`sales_amount` 不含稅，`tax_amount` 是明細的稅額。

**稅率。** `tax_rate` 是小數，例如 `0.05`。core 只接受 MIG 的稅率：`0`、`0.01`、`0.02`、`0.05`、`0.15`、`0.25` `[mig 表 4-18]`。開立時的預設值由品項決定，不看表頭：有應稅品項時是 `0.05`，否則是 `0`。特種稅額品項沒有預設值。應稅品項只能用一般稅率 `0.05`：法律規定一般稅率是 5% 到 10%（營業稅法第 10 條），MIG 的其他稅率屬於特種稅額（第 11 至 13 條）。加值中心無法送出某個稅率時，adapter 丟出 `UnsupportedError`。即使 core 現在也做同樣的檢查，每個 adapter 仍保留自己的檢查。一般稅率調整時，core 會先改，加值中心可能還只有 5%。

**Input 檢查。** adapter 執行前，core 會先檢查。用 `.new` 直接建立的 value object 也會經過和 Hash 一樣的檢查。

- `ubn` 是 8 位數字，也就是企業的統一編號。MIG 表 4-7 允許 8 到 10 位的 BAN，但 9 位和 10 位的形式不用在這裡的買方。B2B 發票一定要有 `ubn`。如果呼叫端指定了 `category`，必須和 `ubn` 一致。
- 總計是整數，而且不能是負數。品項的數量、單價、金額是數字，最多 7 位小數。發票品項可以是負數，例如折扣列。折讓品項不可以是負數（MIG 4.1），金額必須是整數（MIG G0401）。
- 金額和品項一致，規則見上面的「金額」。
- 手機條碼是 `/` 加 7 個字元。自然人憑證是 2 個英文字母加 14 個數字。這些格式來自 ECPay 和 ezPay 的文件，MIG 只列出載具類別。
- 作廢原因是 1 到 20 個字元。作廢折讓的原因可以不給，沒給時 core 補上 `作廢折讓`。
- 捐贈和載具可以同時給，MIG 允許這樣做。

**狀態。** 加值中心的狀態無法對應到 `InvoiceStatus` 時，`QueryInvoiceResult#status` 為 `nil`。`Provider#query_statuses` 列出 adapter 會回傳的狀態，預設是全部。加值中心分辨不出某些狀態時，adapter 會列得比較少，發票在其他狀態時回傳 `nil`。共用 contract 會依這份清單檢查每個 adapter：列出的狀態一定要回傳，沒列出的一定是 `nil`。

**錯誤。** 每一種失敗都是 `Einvoice::Error`，不會是 Ruby 原生的錯誤。錯誤類別分成兩組：

| 分組 | 類別 | 失敗的原因 |
| --- | --- | --- |
| 發票 | `ValidationError`、`NotFoundError`、`ConflictError`、`NumberExhaustedError` | 請求違反財政部的規則，或發票不在需要的狀態。在每一家加值中心的意思都相同 |
| 加值中心 | `AuthError`、`NetworkError`、`ProviderError`、`UnsupportedError` | 帳號、連線、加值中心自己的服務，或它不支援的功能 |

為加值中心的錯誤代碼決定類別時，依序回答這些問題：

1. 問題出在加值中心那一邊嗎？例如帳號、連線、它的服務，或它不支援的功能。是的話，類別在加值中心這一組。
2. 呼叫端能修改請求裡的某個欄位來解決嗎？能的話是 `ValidationError`。如果只有這家加值中心不接受這個欄位，則是 `UnsupportedError`（見下方說明）。
3. 都不是的話，問題出在請求指定的那張發票或折讓。它不存在時是 `NotFoundError`，狀態不對時是 `ConflictError`。

`NumberExhaustedError` 是唯一不在這些問題裡的情況：賣方已經沒有發票號碼可以用。

- core 會檢查所有加值中心都適用的 MIG 規則，例如欄位長度，所以每一家的結果都相同。adapter 只檢查自己加值中心的規則。
- MIG 允許、但這家加值中心不接受的輸入，丟 `UnsupportedError`。例如欄位超過加值中心自己的長度限制，或品項單價必須是整數。換一家加值中心可能就能接受。`ValidationError` 表示輸入違反 MIG 的規則，或缺少這次呼叫需要的資料，所以任何一家都不會照原樣接受。
- adapter 為了補上缺少的欄位而自己發出的查詢，屬於加值中心這一組。查詢失敗時，adapter 丟出帶有 `Reason::LOOKUP_FAILED` 的 `ProviderError`。錯誤訊息會指出它需要哪個欄位，`cause` 是查詢本身的錯誤。所以 `NotFoundError` 一定是指這次呼叫的對象本身不存在，例如它指定的那張發票。
- 遇到我們不認得的錯誤代碼時，每家加值中心有自己的預設類別。第 6.4 節寫明預設類別和依據。
- body 不是加值中心的回應時，HTTP 5xx 和 429 是 `NetworkError`，呼叫端可以重試。adapter 讀得懂的 body，不管 HTTP 狀態是什麼，都依 body 決定錯誤。例如 ECPay 金鑰錯誤時，回的是 HTTP 500 加上正常的 envelope。header 已經收到、但 body 沒有收到時，`NetworkError` 會保留 HTTP 狀態，所以 HTTP 429 仍然是 `RATE_LIMITED`。
- client 只 rescue 連線錯誤。adapter 自己的 bug 不是 `NetworkError`。
- `Reason::RETRY_LATER` 表示加值中心說「現在不行，晚一點再試」，例如發票上傳前就作廢。
- 請求時間被拒絕時，每家都是 `AuthError`，reason 是 `Reason::STALE_TIMESTAMP`。原因是呼叫端伺服器的時鐘不準。provider 會連同時間一起驗證請求，所以時鐘修好之前，重試也會得到同樣的錯誤。

**Capability。**

- `QUERY_BY_ORDER_ID` 表示加值中心可以只靠呼叫端知道的資料找到發票，不需要發票號碼。呼叫端傳一個帶有 `order_id` 的 `InvoiceReference`；加值中心需要時，再加上 `total_amount`。
- `CARRIER_VALIDATION` 表示 adapter 實作了 `Provider#validate_carrier`。

**連線。** `base_url` 一定要用 https，只有 localhost 可以用 http。也不能帶帳號或密碼，因為 `inspect` 會顯示它。也不能帶查詢字串或 fragment，因為 client 會在後面接上路徑。`spec/support/shared_examples/provider_client.rb` 會對每個 client 檢查這些規則，以及上面的錯誤規則。

## 來源與可信度

筆記裡的每一項事實都有來源標記。標記告訴你這項事實有多可信。每份筆記的開頭都會列出它用到的標記。

| 來源類型 | 標記範例 | 可信度 |
| --- | --- | --- |
| 加值中心的文件 | `[doc]`，或每份文件一個短標記，例如 `[inv]` | documented：加值中心這樣說，但沒有人實際驗證過 |
| 我們的 live 測試與錄製的回應 | `[live]` | verified：我們親眼看過。筆記會寫明日期 |
| 正式環境中執行的程式碼，或正式環境使用者的回報 | `[prod]` | 在正式環境驗證過 |
| 我們的 2.x adapter 程式碼 | `[code]` | 我們的 adapter 怎麼做。不能證明 API 實際的行為 |
| 1.x client 的程式碼 | `[1x-code]` | 舊版 client 怎麼做。它在正式環境執行了很多年 |
| 財政部規格 | `[mig 表 x-y]` | 規格本身。見 MIG 筆記 |
| 其他 SDK 的 wire fixture，由該 SDK 的作者實際執行過 | `[fixture]` | 由對方驗證過。筆記會寫明時間和來源 |

另外有兩個沒有標記的註明：

- **（推論）**：我們從其他事實推論出來的。內文會寫明是從哪些事實推論的。這是關於加值中心的說法。
- **unknown（未知）**：我們不知道。會列在待解問題裡。

第 4 節和 6.4 的錯誤類別欄不是關於加值中心的事實，而是 adapter 要遵守的對應方式：要送哪個欄位、要丟哪個錯誤類別。這些內容要在寫 adapter 之前，依照加值中心的文件和 unified model 寫好。adapter 不得不採用不同做法時，就在同一個 pull request 裡修改筆記。

`[doc]` 一律指加值中心自己的文件。我們自己過去寫的摘要用別的標記。

如果 live 測試顯示加值中心的文件寫錯了，兩者都要保留：先寫文件怎麼說，再寫 API 實際怎麼做。

## 加值中心筆記的格式

每份加值中心筆記都依序使用下面這些段落。段落可以很短，但不要刪掉。

### 1. 狀態與來源

- 哪一個 API、哪一個版本，以及 2.x 有沒有對應的 adapter。
- 一行說明這份筆記可以信到什麼程度：有沒有 adapter，有沒有任何內容經過 live 驗證。
- 文件屬於誰，附上連結，並註明本筆記是我們的整理。
- 來源表：標記、來源、日期、提供了哪些內容。
- 怎麼檢查官方有沒有更新：更新記錄頁、版本號或檔案日期。

### 2. 連線

主機、帳號、測試帳號、簽章或加密，以及請求和回應的封包結構。附上一組真實或文件上的完整請求與完整回應範例。如果有幫助，同時列出加密前和加密後的內容。

**API 的限制。** 寫明 API 沒有保護的地方，讓使用者知道自己要防範什麼：例如回應沒有簽章、帳號密碼放在 URL 裡，或固定的 IV。

**官方測試向量。** 列出文件裡每一個同時給出輸入和輸出的範例，包括簽章、加密或檢查碼：金鑰、輸入，以及預期的結果。註明哪個 spec 用了它。如果文件沒有，也要寫明。測試向量不需要測試帳號就能驗證傳輸格式，所以寫 adapter 之前，先到附錄裡找。

### 3. 操作

列出 endpoint。只詳細說明五個 unified 操作會用到的 endpoint。其他的整理成一張表，每個一行，讓 adapter 可以透過 `raw` 呼叫。

### 4. 對應到 unified API

這是最主要的段落，放 adapter 必須做的每一個決定。能用表格就用表格，不要用長段文字。

- **4.1 操作。** 每個 unified 操作一列：使用哪個 endpoint、需要 reference 的哪些欄位，以及呼叫端還必須在 `provider_options` 傳什麼。
- **4.2 欄位。** 每個操作一張表，請求和結果都要：unified 欄位、加值中心欄位、規則或預設值。註明哪些 unified 欄位不會送出，以及哪些結果欄位由 adapter 自己填。日期和 reference 照 [unified model](#unified-model)。
- **4.3 金額與稅額。** `AmountSummary` 和品項金額怎麼對應到加值中心的總計，發票和折讓都要寫。註明金額是否含稅、由誰計算稅額，以及怎麼四捨五入。
- **4.4 狀態。** 加值中心的狀態值，以及各自對應的 unified `InvoiceStatus`。
- **4.5 時限。** 期限與延遲：上傳時間、作廢期限、新開立的發票什麼時候可以作廢。
- **4.6 Capabilities。** `Capability::ALL` 的每個 flag 一列：API 是否支援、adapter 是否宣告，以及有什麼條件。
- **4.7 與 MIG 的差異。** 加值中心比 MIG 嚴格、寬鬆，或不一樣的地方。
- **4.8 Contract 與 live 測試。** 任何會影響 shared contract（`spec/support/shared_examples/invoice_provider.rb`）或 live spec 執行方式的事：測試環境、號碼格式、contract 沒有傳的輸入，以及在測試中無法執行的步驟。

### 5. 欄位參考

4.1 用到的 endpoint 的請求與回應欄位，以及它們的規則。「M」表示必填，「O」表示選填。條件寫在規則欄，例如「`Print` 為 `1` 時 M」。

### 6. 代碼

列舉值與錯誤代碼。錯誤代碼表的欄位依序是：代碼、意思、unified 錯誤類別、`Reason`、來源。還沒決定的類別就留空。

### 7. 待解問題

所有標為 unknown 的事項，集中成一份清單。

## 規格筆記的格式

規格（例如 MIG）不是 API。它的筆記包含：

1. **狀態與來源。** 和加值中心筆記相同。
2. **內容。** 訊息或資料。內容變長時，拆成多個檔案。
3. **對應到 unified API。** 規格告訴我們關於 unified model 的事。
4. **待解問題。**

## API 版本

同一家加值中心可能同時有多個 API 版本在使用。每個版本各有一份筆記，以版本命名，例如 `tradevan/defaultapi.md`。只要還有人在用舊版 API，新版的筆記就不會取代舊版的筆記。
