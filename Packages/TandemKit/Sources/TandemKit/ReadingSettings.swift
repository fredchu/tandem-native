import Foundation

/// 跟網頁版的裝置偏好同名。簡轉繁另按書籍同步。
public struct ReaderTypography: Codable, Equatable, Sendable {
  public var font = "sans"
  public var align = "book"
  public var layout = "scroll"
  public var vertical = "book"
  public var bilingual = "both"
  public var pad = 22.0  // 左右留白，點
  public var measure = "normal"  // 一行最長：narrow｜normal｜wide
  public var spacing: Double?  // 段落間距，幾個字高；沒有就照書本
  public var indent = "book"
  public var bookStyle = false  // 書自己設的整頁留白、底色、字級、行高
  public var pageAnim = true  // 翻頁滑過去，還是直接換
  public init() {}
}
extension ReaderTypography {
  // 舊版存下來的沒有新欄位。少一欄就解不開的話，使用者的全部設定會一起不見
  public init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) throws {
      if let saved = try box.decodeIfPresent(T.self, forKey: key) { value = saved }
    }
    self.init()
    try read(.font, &font)
    try read(.align, &align)
    try read(.layout, &layout)
    try read(.vertical, &vertical)
    try read(.bilingual, &bilingual)
    try read(.pad, &pad)
    try read(.measure, &measure)
    spacing = try box.decodeIfPresent(Double.self, forKey: .spacing)
    try read(.indent, &indent)
    try read(.bookStyle, &bookStyle)
    try read(.pageAnim, &pageAnim)
  }
}

struct ConversionSettings: Codable, Sendable {
  var values = [String: Bool]()
  var pending = Set<String>()
  var failed = Set<String>()
  var retry = Retry()
  var follow: Set<String>?  // 改過簡轉繁，已分享的網址還沒跟著改
}

extension LibraryStore {
  public func s2t(for id: String) -> Bool {
    annotations.settings.values[id] ?? annotations.conversions[id] ?? records[id]?.item.simplified ?? false
  }

  public func setS2T(_ value: Bool, for id: String) throws {
    guard records[id] != nil else { throw ReaderError.missing }
    var next = annotations.settings
    next.values[id] = value
    next.pending.insert(id)
    next.follow = (next.follow ?? []).union([id])
    next.failed.remove(id)
    next.retry = Retry()
    try saveSettings(next)
    applyConversion(id, value)
    if env?.allowsWrites == true { Task { await flush() } }
  }

  func followed(_ id: String) {
    var next = annotations.settings
    next.follow?.remove(id)
    try? saveSettings(next)
  }

  private func saveSettings(_ next: ConversionSettings) throws {
    guard let disk else { throw ReaderError.missing }
    try disk.queue.write { db in try Disk.set(db, "conversionSettings", next) }
    annotations.settings = next
    counts()
  }

  private func applyConversion(_ id: String, _ value: Bool) {
    guard annotations.conversions[id] != value else { return }
    annotations.conversions[id] = value
    readers[id]?.session?.convert(value)
    if readers[id]?.session != nil { Task { await refreshMarks(id, value) } }
  }

  func fetchSetting(_ id: String) async {
    let before = annotations.settings.values[id]
    guard !annotations.settings.pending.contains(id), !annotations.settings.failed.contains(id) else { return }
    do {
      let data = try await fetch("/api/settings/" + id)
      let settings = try JSONDecoder().decode(Detail.Settings.self, from: data)
      var next = annotations.settings
      guard !next.pending.contains(id), !next.failed.contains(id), next.values[id] == before else { return }
      let value = settings.s2t ?? records[id]?.item.simplified ?? false
      if next.values[id] != value {
        next.values[id] = value
        try saveSettings(next)
      }
      applyConversion(id, value)
    } catch { judgeSingle(Trouble(error)) }
  }

  func moveSetting(from source: String, to id: String) throws {
    var next = annotations.settings
    guard let value = next.values.removeValue(forKey: source) else { return }
    let pending = next.pending.remove(source) != nil
    let failed = next.failed.remove(source) != nil
    if next.follow?.remove(source) != nil { next.follow?.insert(id) }
    if next.values[id] == nil || (pending && !next.pending.contains(id)) {
      next.values[id] = value
      if pending { next.pending.insert(id) }
      if failed { next.failed.insert(id) }
    }
    try saveSettings(next)
  }

  func flushSettings() async -> Trouble? {
    guard env?.allowsWrites == true, !annotations.settings.retry.waits else { return nil }
    while let id = annotations.settings.pending.sorted().first, !Task.isCancelled {
      let value = annotations.settings.values[id]
      let path = "/api/settings/" + id
      var failed = false
      do {
        // PUT 會整份取代。先讀最新值，保留其他用戶端的欄位。
        let data = try await fetch(path)
        var body = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) as? [String: Any] ?? [:]
        guard annotations.settings.values[id] == value else { continue }
        body["s2t"] = value
        try await put(path, JSONSerialization.data(withJSONObject: body))
      } catch let error as HTTPFailure where [400,404].contains(error.code) {
        failed = true
      } catch {
        let trouble = Trouble(error)
        if ![.identity, .cancelled, .offline, .timeout].contains(trouble) {
          var next = annotations.settings
          next.retry.fail()
          do { try saveSettings(next) } catch { return .server }
        }
        return trouble
      }
      var next = annotations.settings
      guard next.values[id] == value else { continue }
      next.pending.remove(id)
      if failed { next.failed.insert(id) }
      next.retry = Retry()
      do { try saveSettings(next) } catch { return .server }
    }
    return nil
  }
}

extension ReaderSession {
  func readerItem(_ data: Data, _ conversion: Bool) -> Any {
    guard var detail = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return NSNull()
    }
    var settings = detail["settings"] as? [String: Any] ?? [:]
    settings["s2t"] = conversion
    detail["settings"] = settings
    return detail
  }

  func convert(_ value: Bool) {
    if isReady { call("await reader.convert(on)", ["on": value]) }
  }
}
