# 並讀 Tandem 原生 App（iPhone／Vision Pro）

[並讀 Tandem](https://github.com/fredchu/tandem-reader) 的原生用戶端。一邊讀電子書或文章，一邊聽同一份內容的有聲版，聲音唸到哪，畫面就標到哪。

書櫃、播放器、設定都用 SwiftUI 原生元件。內文用不連網的 WKWebView 排版，跟網頁版是同一套排版程式，所以位置和畫線對得上。

*A native SwiftUI client for [Tandem](https://github.com/fredchu/tandem-reader), a self-hosted read-along reader, for iPhone and Apple Vision Pro. You need your own Tandem server. The interface is in Traditional Chinese.*

這是我自己在用的 App，沒有上架 App Store。要用的話，請自己編譯，並且先架好一台 Tandem 伺服器。

## 功能

- **離線**：文章和書的文字存在裝置裡，沒有網路也能讀。書的聲音可以另外下載。
- **跟讀**：背景播放、鎖定畫面控制、調整速度、睡眠定時。
- **版面**：捲動、單欄翻頁、直排；Vision Pro 另有雙欄翻頁。
- **排版**：字級、行高、字體、左右留白、一行最長、段落間距、首行縮排、對齊。
- **畫線與備註**：跟伺服器同步。
- **中英對照**：可以兩種都顯示，或只看一種。
- **簡轉繁**、搜尋、目錄、分享。

Vision Pro 上，關掉視窗、回主畫面或摘下眼鏡，聲音會暫停並停在原位，不會自己接著播。

## 編譯

需要 Xcode（含 iOS 26.1 與 visionOS 26.0 以上的 SDK）和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

1. 複製設定檔。`Local.xcconfig` 不進 git。

   ```sh
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

2. 在 `Config/Local.xcconfig` 填自己的開發者團隊代號、套件代號、伺服器網址。網址要寫成 `https:/$()/主機`，因為這種檔案把 `//` 當成註解。
3. 產生專案，再用 Xcode 開啟 `TandemNative.xcodeproj`。

   ```sh
   xcodegen generate
   ```

`TANDEM_ALLOWS_WRITES` 預設是 `NO`：進度、畫線只存在裝置裡，不會送到伺服器。確認一切正常後再改成 `YES`。

App 沒有自己的登入畫面。請把伺服器放在私人網路裡，例如 Tailscale，不要直接開放到網際網路。

還沒有伺服器，也可以先看介面：在 Xcode 的執行參數加上 `-demo`，會用內建的示範資料。

## 專案結構

| 位置 | 內容 |
|---|---|
| `App/` | 畫面與 App 狀態 |
| `Packages/TandemKit/` | 資料庫、同步、播放、內文卡片 |
| `ReaderWeb/` | 內文排版的網頁程式，打包後放進 `TandemKit`。改了要執行 `npm ci && npm run build` |
| `ReaderWeb/upstream/` | 原樣取自 tandem-reader 的排版引擎，來源見 [`UPSTREAM.md`](ReaderWeb/UPSTREAM.md) |
| `Tools/demo/` | 測試用的示範伺服器，需要 `~/dev/tandem-reader` 有一份網頁版原始碼 |
| `docs/design.md` | 設計稿與當時的取捨 |

資料層的測試不需要伺服器：

```sh
swift test --package-path Packages/TandemKit
```

## 授權

Apache-2.0，見 [LICENSE](LICENSE)。

內附的第三方內容照各自的授權：

- 思源宋體、霞鶩文楷、Barlow Condensed：SIL Open Font License，授權檔在字型旁邊
- OpenCC（簡轉繁）：見 [`OpenCC-LICENSE`](Packages/TandemKit/Sources/TandemKit/Reader/OpenCC-LICENSE) 與 [第三方聲明](Packages/TandemKit/Sources/TandemKit/Reader/OpenCC-THIRD_PARTY_LICENSES.md)
- [GRDB.swift](https://github.com/groue/GRDB.swift)：MIT，編譯時下載
