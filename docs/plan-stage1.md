# 並讀原生元件版 第一階段 Implementation Plan

> **For agentic workers:** 兩席協作（Rex）。U＝UI 席（Claude）、D＝資料席（Codex）。步驟用 `- [ ]` 追蹤。

**Goal:** 裝得上手機、離線可用的書櫃與閱讀：五個分頁、滑動換清單、全部文章文字離線、文章／epub／逐字稿可開、進度同步。

**Architecture:** `TandemKit` 套件（D）持有資料庫、檔案、同步與閱讀內容供應；`App`（U）只讀 `TandemKit` 公開介面。內文卡是不連網的 WKWebView，跑從 tandem-reader 移植的 `reader.js`（D）。

**Tech Stack:** Swift 6、SwiftUI、iOS 26.0、GRDB 7、XcodeGen、esbuild、XCTest／Swift Testing。

**Spec:** `docs/design.md`

## Global Constraints

- iOS 26.0 起，只做 iPhone；Xcode 27.2；模擬器 iOS 26.3（iPhone 17e、17 Pro、17 Pro Max）。
- 畫面不得等網路。`App/` 不得出現 `URLSession`。
- WebView 不得連外：內容安全政策加網址處理器兩層擋。
- 不改 `~/dev/tandem-reader`、`~/dev/tandem-reader-ios`、伺服器、部署。
- 自動測試只連示範伺服器。真實伺服器第一階段**只准 GET**；寫入一律由程式層擋掉，直到 Fred 同意實機使用。
- repo 內不可出現真實伺服器網址、帳號、書庫內容。真實網址只在 `Config/Local.xcconfig`（gitignore）。
- 文案繁體中文白話。色值照 `~/dev/tandem-reader/src/app.css`。
- git 一律明確路徑加入，不用 `git add -A`／`.`。不 push。

## 檔案與所有權

| 路徑 | 誰 |
|---|---|
| `Packages/TandemKit/**`（含 Tests） | D |
| `ReaderWeb/**`（TypeScript、樣式、打包、對照測試） | D |
| `Tools/**`（示範伺服器包裝、唯讀代理、檢查腳本） | D |
| `App/**`、`AppUITests/**`、`project.yml`、`Config/**` | U |
| `docs/**`、`Packages/TandemKit/Sources/TandemKit/Contract.swift` | U 寫，D 可提修改 |

U 在 `~/dev/tandem-native` 分支 `ui`；D 在 `~/dev/tandem-native-data` 分支 `data`。每個任務完成就 commit，U 負責併進 `main`。

## 交接介面（Contract.swift，兩席都照這份；要改先講）

```swift
public enum ItemKind: String, Codable, Sendable { case md, epub, audio }
public enum LocalState: String, Codable, Sendable { case none, queued, partial, complete, failed }
public struct PubDate: Codable, Hashable, Sendable { public var date: String; public var prec: String } // prec: day|month|year

public struct LibraryItem: Identifiable, Hashable, Sendable {
  public var id: String, no: Int?, kind: ItemKind, title: String, author: String
  public var source: String, category: String?, added: Date, firstSeen: Date
  public var published: PubDate?, pubSort: String?
  public var audioDuration: TimeInterval?      // nil = 沒有聲音
  public var bilingual: Bool, imageBook: Bool, simplified: Bool, chapters: Int
  public var progress: Double?                 // 0...1；nil = 沒打開過
  public var progressChapter: Int?, progressAt: Date?
  public var text: LocalState, images: LocalState, audio: LocalState, pinned: Bool
  public var hasConflict: Bool, coverFile: URL? // 本機檔案網址
}

public struct SyncStatus: Equatable, Sendable {
  public enum Phase: Equatable, Sendable { case idle, library, texts(done: Int, total: Int), images(done: Int, total: Int) }
  public enum Link: Equatable, Sendable { case unknown, online, offline, unauthorized }
  public var phase: Phase, link: Link, lastSuccess: Date?, pendingWrites: Int, deadWrites: Int
}

@MainActor @Observable public final class LibraryStore {
  public private(set) var items: [LibraryItem]   // 啟動時由本機資料庫填入，之後隨資料庫變動
  public private(set) var isLoaded: Bool         // 本機讀完＝true，與網路無關
  public private(set) var status: SyncStatus
  public init(environment: TandemEnvironment)
  public func start()                            // 讀本機後開始同步；可重複呼叫
  public func refresh() async                    // 下拉更新
  public func setPinned(_ id: String, _ on: Bool)
  public func markFinished(_ id: String)
  public func restart(_ id: String)
  public func openReader(_ id: String) async throws(ReaderError) -> ReaderSession
  public static func preview(_ items: [LibraryItem], status: SyncStatus) -> LibraryStore
}
public struct TandemEnvironment: Sendable { public init(baseURL: URL, root: URL, allowsWrites: Bool) }
public enum ReaderError: Error, Equatable { case notOnDevice, missing, unreadable }

public struct Chapter: Hashable, Sendable { public var index: Int, title: String, subs: [Sub]
  public struct Sub: Hashable, Sendable { public var id: String, title: String } }

@MainActor @Observable public final class ReaderSession {
  public let item: LibraryItem, chapters: [Chapter]
  public private(set) var chapter: Int, overall: Double, remaining: TimeInterval
  public private(set) var conflict: RemotePosition?
  public private(set) var missingImages: Int, isReady: Bool, failure: ReaderError?
  public let webView: WKWebView                  // 已設好網址處理器；U 只負責擺放與外觀
  public func apply(_ style: ReaderStyle)
  public func go(chapter: Int, anchor: String?)
  public func resolve(_ choice: ConflictChoice)  // .here / .there
  public func close() async                      // 存最後位置
  public var onTap: (@MainActor (ReaderTap) -> Void)?       // .blank / .image(URL) / .link(URL)
  public var onScroll: (@MainActor (ReaderScroll) -> Void)? // .down / .up / .top / .bottom
}
public struct RemotePosition: Equatable, Sendable { public var chapter: Int, chapterTitle: String, overall: Double, at: Date }
public struct ReaderStyle: Equatable, Codable, Sendable { // 預設值照網頁版 prefs
  public var theme: String /* cassette|kraft|night|ink|navy */, fontSize: Double /* 17 */, lineHeight: Double /* 1.85 */
  public var topInset: Double, bottomInset: Double }
```

## Review Focus

1. 同步跑到一半被系統殺掉：重開後不可有標「完整」卻打不開的項目（D3）。
2. 伺服器正在重掃，回空的或少很多的書目：舊書櫃不可消失（D2）。
3. 離線讀完後，另一台已讀到別處：不可互蓋，要問（D5）。
4. 在 605 列的分組快速左右滑並馬上點列：要打開看到的那一列（U3）。
5. 最大無障礙字級與 60 字長標題：列不重疊、分頁鈕點得到（U2）。

## D 席任務

### D1 內容供應與示範環境
- 產出：`Tools/demo/run.sh`（包裝 `~/dev/tandem-reader-ios/Tools/demo-server`，公版內容 ≥30 項，含 md、epub、直排 epub、audio、配對書、簡體、外站圖、壞檔）；`Tools/readonly-proxy.mjs`（只有 GET 轉給 `UPSTREAM`，其他方法回 405 並記錄）。
- [ ] 測試：代理對 `PUT /api/progress/x` 回 405 且上游收到 0 個請求。
- [ ] `Tools/demo/run.sh --check` 印出各種類數量，缺一種就非 0 結束。Commit。

### D2 資料庫與書目同步
- 產出：`LibraryStore`（不含 `openReader`）、GRDB 遷移 v1。
- [ ] 測試 `emptyLibraryKeepsOldItems`：先同步 30 項，再回 `items: []` → 仍 30 項。
- [ ] 測試 `shrinkOver20PercentPausesDeletion`：30→20 項 → `items` 為 20，被移除項的本機檔案仍在。
- [ ] 測試 `firstSyncUsesAddedAsFirstSeen`、`laterItemsUseArrivalTime`。
- [ ] 測試 `replacedIdMovesPinAndPending`：新 `id` 的 `movedFrom` 含舊 `id` → `pinned`、待送進度轉到新 `id`。
- [ ] 測試 `loadsFromDiskWithoutNetwork`：伺服器關閉，`start()` 後 1 秒內 `isLoaded == true` 且 30 項。Commit。

### D3 檔案離線
- 存放：`Application Support/Tandem/content/<id>/`，不備份。暫存→核對大小→改名→資料庫登記。
- 抓取順序：使用者剛點的 > 按了存的 > 全部 md 與 Podcast 文字 > 30 天內的圖。文字每 7 天重新核對。圖片只在 Wi-Fi；上限 2GB，先清最久沒開的，**不清 pinned**。
- [ ] 測試 `killDuringDownloadNeverLeavesFalseComplete`：在每個寫入步驟注入中止，重開後 `complete` 的項目逐一可讀。
- [ ] 測試 `evictionSkipsPinned`、`missingFileDowngradesState`、`externalImageFailureDoesNotBlockText`、`revalidationReplacesChangedHtml`。Commit。

### D4 reader.js 移植
- 從 `tandem-reader` 固定 commit `26ebde4` 取 `engine.ts`、`textindex.ts`、`shared/`，原檔不改；`ReaderWeb/UPSTREAM.md` 記 commit。
- `reader-host.ts` 移植 `Reader.svelte` 的 `openAt`（358–390）、`applyFlow`（393–412）、`currentPos` 與 `overall`（166–173、485–504）、樣式（1860–1925、2584 起）。第一階段不含跟讀、畫線操作。已有畫線要照樣顯示。
- 所有資源由 `WKURLSchemeHandler` 從本機回應；CSP `default-src 'none'`，只放行自訂網址。
- [ ] 對照測試：同一批示範 md、epub、直排、雙語、簡體，各取 10 個位置，網頁版與本移植的 `{ch, off, ctx}` 完全相同，`all` 差 < 0.001。
- [ ] 測試 `webViewMakesNoNetworkRequests`：內文塞外站圖、`@import`、`<script>` → 對外請求 0、程式不執行。Commit。

### D5 閱讀工作階段與進度
- 產出：`openReader`、`ReaderSession`、待送清單（進度）。
- [ ] 測試 `offlineProgressSurvivesKillAndSendsOnce`。
- [ ] 測試 `newerRemoteBecomesConflictNotOverwrite`：`baseAt`=100、本機寫 200、伺服器現為 150 且位置不同 → 不送 PUT，`hasConflict == true`。
- [ ] 測試 `raceBetweenGetAndPutIsDetected`：伺服器只比時間戳，GET 與 PUT 之間另一台寫入會被蓋。PUT 成功後讀 `/api/progress/:id/history`，若有 `at` 大於 `baseAt` 且不是本機送的、位置又不同的紀錄 → `hasConflict == true`，`conflict` 帶那一筆。
- [ ] 測試 `choosingHereSendsFreshTimestamp`、`unauthorizedHoldsQueue`（401、403）、`badRequestGoesToDeadList`（400、404）。
- [ ] 測試 `allowsWritesFalseNeverSends`。
- [ ] 測試 `closeWhileDetachedKeepsLastGoodPosition`：WebView 已離開畫面再 `close()` → 存的是最後量得到的位置，不是章末。Commit。

## U 席任務

### U1 專案骨架與外觀
- `project.yml`、`Config/`、`App/Theme/`（五主題色、Barlow Condensed、三色條、九種狀態記號、捲盤）。
- [ ] `xcodebuild build` 過；展示頁在淺深色截圖，與 `DESIGN.md` 色值逐一相符（單元測試比對 hex）。Commit。

### U2 列、分段、在讀、書、搜尋、設定
- [ ] 單元測試 `everyItemAppearsOnceAcrossArticlesAndBooks`：用 11 個來源、三種 `kind` 的樣本，聯集等於全集、交集為空；新來源自動歸位。
- [ ] 單元測試：分段標題（今天、昨天、這週、按月）、搜尋多詞全符合、排序缺日期排最後。
- [ ] 截圖：17e 與 Pro Max × 淺色、深色、最大無障礙字級。Commit。

### U3 玻璃分組列＋滑動
- [ ] 單元測試 `indicatorInterpolates(progress:)`：0、0.5、1 時底片位置與寬度為兩組的線性內插。
- [ ] 介面測試：左右滑換組、點分組、往返後捲動位置不變、快滑後點列打開同一標題、減少動態時不滑動。Commit。

### U4 閱讀畫面
- 系統推入、邊緣返回、上下列隨捲動收放、目錄 sheet、基本字級與主題、衝突詢問、缺圖說明、文末下一篇、有聲項目標「聲音下一版加入」不放假播放鍵。
- [ ] 介面測試：開文章→捲→返回→列上進度更新；邊緣右滑返回；每種 `ReaderError` 有說明與出路。Commit。

### U5 整合與驗收
- [ ] 併 `data`、`ui`，以示範伺服器跑完整流程，再用唯讀代理跑真實書庫。
- [ ] 設計稿「怎麼算完成」中第一階段適用的：離線、中途斷線、分組完整、滑動、外觀，逐項留證據在 `docs/evidence-stage1.md`。
- [ ] 互審：D 審 U 的介面程式與規格符合度；U 審 D 的同步與移植。各自換方法重測。
