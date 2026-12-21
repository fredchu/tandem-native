import Foundation

// 兩席的交接介面：畫面只認得這些型別。要改先講，由協調席裁決、D 席修改。

public enum ItemKind: String, Codable, Sendable { case md, epub, audio }

public enum LocalState: String, Codable, Sendable { case none, queued, partial, complete, failed }

public struct PubDate: Codable, Hashable, Sendable {
    public var date: String
    public var prec: String // day｜month｜year
    public init(date: String, prec: String) { self.date = date; self.prec = prec }
}

public struct LibraryItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var no: Int?
    public var kind: ItemKind
    public var title: String
    public var author: String
    public var source: String
    public var category: String?
    public var added: Date
    public var firstSeen: Date // 第一次出現在這台手機；首次同步時等於 added
    public var published: PubDate?
    public var pubSort: String?
    public var audioDuration: TimeInterval? // nil＝沒有聲音
    public var bilingual = false
    public var imageBook = false
    public var simplified = false
    public var chapters = 1
    public var progress: Double? // 0...1；nil＝沒打開過
    public var progressChapter: Int?
    public var progressAt: Date?
    public var text: LocalState = .none
    public var images: LocalState = .none
    public var audio: LocalState = .none
    public var pinned = false // 按過「存到手機」
    public var hasConflict = false
    public var coverFile: URL? // 本機檔案
    public var coverPath: String? // 伺服器上的封面；用 LibraryStore.cover(for:) 拿本機的小圖

    public init(id: String, no: Int? = nil, kind: ItemKind, title: String, author: String = "", source: String,
                category: String? = nil, added: Date, firstSeen: Date? = nil) {
        self.id = id
        self.no = no
        self.kind = kind
        self.title = title
        self.author = author
        self.source = source
        self.category = category
        self.added = added
        self.firstSeen = firstSeen ?? added
    }
}

public struct SyncStatus: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle, library
        case texts(done: Int, total: Int)
        case images(done: Int, total: Int)
    }
    public enum Link: Equatable, Sendable { case unknown, online, offline, unauthorized, serverError }

    public var phase: Phase = .idle
    public var link: Link = .unknown
    public var lastSuccess: Date?
    public var pendingWrites = 0
    public var deadWrites = 0
    public var unreadableItems = 0 // 這次書單裡，整項解不開、被跳過的有幾項
    public init() {}
}

public struct TandemEnvironment: Sendable {
    public var baseURL: URL
    public var root: URL // 所有本機資料放這個資料夾底下
    public var allowsWrites: Bool
    public init(baseURL: URL, root: URL, allowsWrites: Bool) {
        self.baseURL = baseURL
        self.root = root
        self.allowsWrites = allowsWrites
    }
}

public enum ReaderError: Error, Equatable, Sendable { case notOnDevice, noSpace, missing, unreadable, stuck } // noSpace：有網路也抓得到，但手機空間滿了存不進來

public struct Chapter: Hashable, Sendable {
    public struct Sub: Hashable, Sendable {
        public var id: String
        public var title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }
    public var index: Int
    public var title: String
    public var subs: [Sub]
    public init(index: Int, title: String, subs: [Sub] = []) { self.index = index; self.title = title; self.subs = subs }
}

public struct RemotePosition: Equatable, Sendable {
    public var chapter: Int
    public var chapterTitle: String
    public var overall: Double
    public var at: Date
    public init(chapter: Int, chapterTitle: String, overall: Double, at: Date) {
        self.chapter = chapter; self.chapterTitle = chapterTitle; self.overall = overall; self.at = at
    }
}

public enum ConflictChoice: Sendable { case here, there }
public enum ReaderTap: Equatable, Sendable { case blank, image(URL), link(URL) }
public enum ReaderScroll: Equatable, Sendable { case down, up, top, bottom }

public struct ReaderStyle: Equatable, Codable, Sendable {
    public var theme = "cassette" // cassette｜kraft｜night｜ink｜navy
    public var typography = ReaderTypography()
    public var fontSize = 17.0
    public var lineHeight = 1.85
    public var topInset = 0.0
    public var bottomInset = 0.0
    public init() {}
}

public struct StoragePolicy: Equatable, Codable, Sendable {
  public enum Images: Equatable, Codable, Sendable { case none, days(Int), all }
  public var images: Images
  public var limitBytes: Int64
  public init(images: Images = .days(30), limitBytes: Int64 = 2_000_000_000) {
    self.images = images
    self.limitBytes = limitBytes
  }
}
public struct StorageUsage: Equatable, Sendable {
  public var text: Int64, images: Int64, audio: Int64
  public init(text: Int64 = 0, images: Int64 = 0, audio: Int64 = 0) {
    self.text = text
    self.images = images
    self.audio = audio
  }
}
