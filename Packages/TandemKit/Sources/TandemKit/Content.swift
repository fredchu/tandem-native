import Foundation

struct Detail: Decodable, Sendable {
  struct Section: Decodable {
    struct Sub: Decodable { let id: String, title: String }
    let title: String, subs: [Sub]?, chars: Int?
  }
  struct Audio: Decodable { let vtt: String }
  struct Settings: Decodable { let s2t: Bool? }
  let id: String, kind: ItemKind, lang: String?, chapters: [Section], cover: String?, audio: Audio?,
    settings: Settings?, simplified: Bool?
  let progress: Position?
}

struct Content: Codable, Sendable, Equatable {
  struct File: Codable, Equatable {
    var name: String
    var bytes: Int64
    var image: Bool
  }
  var folder: String
  var checked = Date()
  var files = [String: File]()
  var pictures = Set<String>()
  var broken: Set<String>?  // 伺服器給不出來的圖，整篇重新核對時才再試
  var shaky: Set<String>?  // 上次暫時抓不到的圖，下次排後面
  var external = 0
  var cover: String?
  func url(_ path: String, root: URL) -> URL? {
    files[path].map { root.appendingPathComponent(folder + "/" + $0.name) }
  }
  func has(_ path: String, root: URL) -> Bool {
    guard let url = url(path, root: root), let file = files[path] else { return false }
    return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(file.bytes)
  }
  func valid(root: URL, images: Bool = false) -> Bool {
    files.allSatisfy { $0.value.image != images || has($0.key, root: root) }
  }
  var missing: Int { pictures.subtracting(files.keys).count }
  // 封面不在內文裡，缺了不算缺圖。
  var missingInText: Int { pictures.subtracting(files.keys).subtracting([cover].compactMap { $0 }).count }
  var wanted: [String] {
    let left = pictures.subtracting(files.keys).subtracting(broken ?? []).sorted()
    return left.filter { shaky?.contains($0) != true } + left.filter { shaky?.contains($0) == true }
  }
  var usage: StorageUsage {
    var u = StorageUsage()
    for file in files.values {
      if file.image { u.images += file.bytes } else { u.text += file.bytes }
    }
    return u
  }
}

typealias Fetch = @Sendable (String) async throws -> Data

// 一次只發佈一個版本，所有路徑來自本機產生的檔名。
struct Download: Sendable {
  let root: URL, id: String, interrupt: Int?, fetch: Fetch
  let previous: Content?
  @concurrent func run() async throws -> Content {
    let fm = FileManager.default
    let parent = "content/" + id + "/"
    var result = Content(folder: parent + UUID().uuidString)
    let final = root.appendingPathComponent(result.folder)
    let staging = final.appendingPathExtension("partial")
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    var folder = root.appendingPathComponent("content")
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try folder.setResourceValues(flags)
    if interrupt == 1 { throw CancellationError() }
    func save(_ path: String, _ data: Data) throws {
      guard !data.isEmpty else { throw ReaderError.unreadable }
      let name = UUID().uuidString + "." + URL(fileURLWithPath: path).pathExtension.prefix(8)
      let file = staging.appendingPathComponent(name)
      try data.write(to: file)
      if interrupt == 2 { throw CancellationError() }
      guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == data.count else {
        throw ReaderError.unreadable
      }
      result.files[path] = .init(name: name, bytes: Int64(data.count), image: false)
    }
    let itemPath = "/api/item/" + id
    let data = try await fetch(itemPath)
    let detail = try JSONDecoder().decode(Detail.self, from: data)
    guard detail.id == id, !detail.chapters.isEmpty else { throw ReaderError.unreadable }
    try save(itemPath, data)
    if let cover = detail.cover {
      result.pictures.insert(cover)
      result.cover = cover
    }
    if let audio = detail.audio {
      let vtt = try await fetch(audio.vtt)
      guard String(decoding: vtt, as: UTF8.self).contains("-->") else {
        throw ReaderError.unreadable
      }
      try save(audio.vtt, vtt)
    }
    let marks =
      "/api/marks/" + id + "?s2t="
      + ((detail.settings?.s2t ?? detail.simplified ?? false) ? "1" : "0")
    try save(marks, try await fetch(marks))
    struct Document: Decodable { var html: String, styles: [String]?, inline: String? }
    var fonts = Set<String>()
    func scan(_ text: String) {
      for m in text.matches(of: #/(?i)(?:\b(?:src|xlink:href)\s*=\s*|url\(\s*)["']?([^"'\s)<>]+)/#) {
        let path = String(m.1).replacingOccurrences(of: "&amp;", with: "&")
        if path.hasPrefix("/api/") {
          if ["woff", "woff2", "ttf", "otf"].contains(
            URL(fileURLWithPath: path).pathExtension.lowercased())
          {
            fonts.insert(path)
          } else {
            result.pictures.insert(path)
          }
        } else if path.hasPrefix("http") {
          result.external += 1
        }
      }
    }
    if detail.kind != .audio {
      for i in detail.chapters.indices {
        let path = detail.kind == .md ? "/api/md/" + id : "/api/doc/" + id + "/\(i)"
        let bytes = try await fetch(path)
        let doc = try JSONDecoder().decode(Document.self, from: bytes)
        guard !doc.html.isEmpty else { throw ReaderError.unreadable }
        try save(path, bytes)
        scan(doc.html)
        scan(doc.inline ?? "")
        for style in doc.styles ?? [] where result.files[style] == nil {
          let css = try await fetch(style)
          scan(String(decoding: css, as: UTF8.self))
          if !css.isEmpty { try save(style, css) }
        }
      }
    }
    for path in fonts { try save(path, try await fetch(path)) }
    // 舊版本已有的圖直接沿用，不重新下載。
    for path in result.pictures {
      guard let old = previous?.files[path], let source = previous?.url(path, root: root),
        (try? fm.copyItem(at: source, to: staging.appendingPathComponent(old.name))) != nil
      else { continue }
      result.files[path] = old
    }
    if interrupt == 3 { throw CancellationError() }
    try fm.moveItem(at: staging, to: final)
    if interrupt == 4 { throw CancellationError() }
    guard result.valid(root: root) else { throw ReaderError.unreadable }
    if interrupt == 5 { throw CancellationError() }
    return result
  }
}

// 只補缺的圖，放進已登記的資料夾；登記之前被中斷，頂多多出沒人用的檔案。
struct Pictures: Sendable {
  let root: URL, room: Int64, fetch: Fetch
  struct Result: Sendable {
    var files = [String: Content.File]()
    var broken = Set<String>()
    var shaky = Set<String>()
    var need: Int64?  // 放不下時，至少需要多少
    var trouble: Trouble?
  }
  // 四張同時抓，但照順序收：空間分給排在前面的，放不下就停。
  @concurrent func run(_ content: Content) async -> Result {
    let wanted = content.wanted
    let folder = root.appendingPathComponent(content.folder)
    var result = Result()
    var used = content.usage.images
    var streak = Streak()
    var answered = false
    await withTaskGroup(of: (Int, Swift.Result<Data, Error>).self) { group in
      var ready = [Int: Swift.Result<Data, Error>]()
      var next = 0
      var turn = 0
      func launch() {
        while next < wanted.count, streak.allows(running: next - turn) {
          let (i, path) = (next, wanted[next])
          group.addTask {
            do { return (i, .success(try await fetch(path))) } catch { return (i, .failure(error)) }
          }
          next += 1
        }
      }
      launch()
      while let (i, data) = await group.next() {
        ready[i] = data
        while let data = ready.removeValue(forKey: turn) {
          let path = wanted[turn]
          turn += 1
          var trouble: Trouble?
          do {
            let bytes = try data.get()
            guard !bytes.isEmpty else { throw ReaderError.unreadable }
            let size = Int64(bytes.count)
            guard used + size <= room else {
              result.need = used + size
              group.cancelAll()
              return
            }
            let name = UUID().uuidString + "." + URL(fileURLWithPath: path).pathExtension.prefix(8)
            try bytes.write(to: folder.appendingPathComponent(name), options: .atomic)
            result.files[path] = .init(name: name, bytes: size, image: true)
            used += size
            answered = true
          } catch {
            trouble = Trouble(error)
            switch trouble {
            case .content:
              result.broken.insert(path)
              answered = true
            case .cancelled, .identity: break
            default: result.shaky.insert(path)
            }
          }
          if streak.add(trouble) {
            result.trouble = trouble
            group.cancelAll()
            return
          }
          // 一張都沒拿到，也算這一篇沒成功。
          if turn == wanted.count, !answered { result.trouble = trouble }
        }
        launch()
      }
    }
    return result
  }
}
