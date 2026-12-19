import Foundation
import Observation
import WebKit

// D 席接手實作；公開簽名是交接介面，不可自行更動。
@MainActor @Observable
public final class ReaderSession {
    public let item: LibraryItem
    public let chapters: [Chapter]
    public private(set) var chapter = 0
    public private(set) var overall = 0.0
    public private(set) var remaining: TimeInterval = 0
    public private(set) var conflict: RemotePosition?
    public private(set) var missingImages = 0
    public private(set) var isReady = false
    public private(set) var failure: ReaderError?
    public let webView: WKWebView
    public var onTap: (@MainActor (ReaderTap) -> Void)?
    public var onScroll: (@MainActor (ReaderScroll) -> Void)?

    init(item: LibraryItem, chapters: [Chapter], webView: WKWebView) {
        self.item = item
        self.chapters = chapters
        self.webView = webView
    }

    public func apply(_ style: ReaderStyle) {}
    public func go(chapter: Int, anchor: String? = nil) {}
    public func resolve(_ choice: ConflictChoice) {}
    public func close() async {}
}
