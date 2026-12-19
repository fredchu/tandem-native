import Foundation

// 播放意圖與跳轉狀態，不碰播放器。從 tandem-reader-ios 的 TandemCore 複製，拿掉網頁溝通用的編號。
// 控制器照這裡回傳的 Seek 去跳，跳完把結果交回 seekCompleted。
struct PlaybackCore {
  enum Reason { case user, quiet }  // quiet：開檔、換檔、跟著閱讀位置移動，不算使用者聽過
  struct Seek: Equatable {
    let t: Double, reason: Reason, token: Int
  }
  enum Completion: Equatable { case ignored, settled(Seek) }
  private(set) var desired = false
  private(set) var pending: Seek?, seeking: Seek?
  private(set) var ready = false, settled = false, ended = false
  private(set) var interrupted = false
  private var startAt = 0.0, nextToken = 0

  private mutating func make(_ t: Double, _ reason: Reason) -> Seek {
    nextToken += 1
    return Seek(t: max(0, t), reason: reason, token: nextToken)
  }
  // 換一個音檔。播放意圖不動。
  mutating func rebuild(at t: Double, keep: Seek? = nil) {
    startAt = t
    ready = false
    settled = false
    ended = false
    seeking = nil
    pending = keep.map { make($0.t, $0.reason) }
  }
  // 還沒完成的跳轉。換音檔時要帶過去。
  var unfinished: Seek? { seeking ?? pending }
  // 回傳要立刻跳的；音檔還沒就緒就先記著。
  mutating func request(_ t: Double, _ reason: Reason) -> Seek? {
    let s = make(t, reason)
    guard ready else {
      pending = s
      return nil
    }
    return start(s)
  }
  private mutating func start(_ s: Seek) -> Seek {
    pending = nil
    seeking = s
    settled = false
    ended = false
    return s
  }
  mutating func becameReady() -> Seek {
    ready = true
    return start(pending ?? make(startAt, .quiet))
  }
  mutating func seekCompleted(_ s: Seek, finished: Bool) -> Completion {
    // 用編號核對，秒數一樣也分得出新舊。
    guard finished, seeking?.token == s.token else { return .ignored }
    seeking = nil
    settled = true
    return .settled(s)
  }
  mutating func play() -> Seek? {
    interrupted = false
    desired = true
    return ended ? request(0, .quiet) : nil  // 播完再按就從頭
  }
  // 使用者自己決定了，打斷結束就不再自動接著播。
  mutating func pause() {
    interrupted = false
    desired = false
  }
  mutating func didEnd() {
    desired = false
    ended = true
  }
  mutating func interruptionBegan() {
    if desired { interrupted = true }
    desired = false
  }
  mutating func interruptionEnded(shouldResume: Bool) -> Bool {
    defer { interrupted = false }
    return interrupted && shouldResume
  }
}

// 規則照網頁版 parseVtt：空行切段，每段找第一個「時間 --> 時間」，後面全是文字。
enum VTT {
  static func parse(_ text: String) -> [(start: Double, end: Double, text: String)] {
    let block = try! NSRegularExpression(
      pattern:
        #"((?:[0-9]+:)?[0-9]+:[0-9]+[.,][0-9]+)\s*-->\s*((?:[0-9]+:)?[0-9]+:[0-9]+[.,][0-9]+)[^\n]*\n([\s\S]+)"#)
    let blank = try! NSRegularExpression(pattern: #"\n\s*\n"#)
    let clean = text.replacingOccurrences(of: "\r", with: "") as NSString
    var blocks = [String]()
    var from = 0
    for m in blank.matches(in: clean as String, range: NSRange(location: 0, length: clean.length)) {
      blocks.append(clean.substring(with: NSRange(location: from, length: m.range.location - from)))
      from = m.range.location + m.range.length
    }
    blocks.append(clean.substring(from: from))
    return blocks.compactMap { b in
      let s = b as NSString
      guard let m = block.firstMatch(in: b, range: NSRange(location: 0, length: s.length)) else { return nil }
      return (
        seconds(s.substring(with: m.range(at: 1))), seconds(s.substring(with: m.range(at: 2))),
        s.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
      )
    }
  }
  private static func seconds(_ s: String) -> Double {
    s.replacingOccurrences(of: ",", with: ".").split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
  }
}

// 一項的聲音：句子、章節、網址。
struct Sound: Sendable {
  var lines: [PlaybackController.Cue], chapters: [PlaybackController.Chapter]
  var titles: [String]
  var url: String, cover: URL?

  init?(_ book: ReaderSession.Book, root: URL) {
    guard let audio = book.detail.audio, let path = audio.url else { return nil }
    let detail = book.detail
    let map = detail.kind == .epub ? audio.cueMap : nil
    let text = book.content.url(audio.vtt, root: root).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    lines = VTT.parse(text ?? "").enumerated().map { i, c in
      .init(id: i, chapter: Self.chapter(of: i, map), start: c.start, end: c.end, text: c.text)
    }
    titles = detail.chapters.map(\.title)
    if let map {
      let (lines, titles) = (lines, titles)
      chapters = map.enumerated().compactMap { n, r in
        guard r.count == 2, r[1] > r[0], lines.indices.contains(r[0]), titles.indices.contains(n) else { return nil }
        return .init(id: n, title: titles[n], start: lines[r[0]].start)
      }
    } else {
      chapters = []
    }
    if chapters.isEmpty { chapters = [.init(id: 0, title: titles.first ?? "", start: 0)] }
    url = path
    cover = book.content.cover.flatMap { book.content.url($0, root: root) }
  }
  // 照網頁版引擎的 chapterOfCue。落在空隙時算前一個有內容的章。
  static func chapter(of i: Int, _ map: [[Int]]?) -> Int {
    guard let map else { return 0 }
    return map.firstIndex { $0.count == 2 && i >= $0[0] && i < $0[1] }
      ?? map.lastIndex { $0.count == 2 && $0[1] <= i && $0[1] > $0[0] } ?? 0
  }
}
