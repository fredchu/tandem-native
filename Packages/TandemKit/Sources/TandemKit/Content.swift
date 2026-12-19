import Foundation

struct Detail: Decodable, Sendable {
  struct Section: Decodable {
    struct Sub: Decodable { let id: String, title: String }
    let title: String, subs: [Sub]?
  }
  struct Audio: Decodable { let vtt: String }
  struct Settings: Decodable { let s2t: Bool? }
  let id: String, kind: ItemKind, chapters: [Section], cover: String?, audio: Audio?,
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
  var external = 0
  var cover: String?
  func url(_ path: String, root: URL) -> URL? {
    files[path].map { root.appendingPathComponent(folder + "/" + $0.name) }
  }
  func valid(root: URL, images: Bool = false) -> Bool {
    files.allSatisfy { path, file in
      guard file.image == images else { return true }
      guard let url = url(path, root: root) else { return false }
      return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(file.bytes)
    }
  }
  var missing: Int { pictures.subtracting(files.keys).count }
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
  let root: URL, id: String, images: Bool, interrupt: Int?, fetch: Fetch
  let previous: Content?
  func run() async throws -> Content {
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
    func save(_ path: String, _ data: Data, image: Bool = false) throws {
      guard !data.isEmpty else { throw ReaderError.unreadable }
      let name = UUID().uuidString + "." + URL(fileURLWithPath: path).pathExtension.prefix(8)
      let file = staging.appendingPathComponent(name)
      try data.write(to: file)
      if interrupt == 2 { throw CancellationError() }
      guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == data.count else {
        throw ReaderError.unreadable
      }
      result.files[path] = .init(name: name, bytes: Int64(data.count), image: image)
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
      for m in text.matches(of: #/(?i)(?:\bsrc\s*=\s*|url\(\s*)["']?([^"'\s)<>]+)/#) {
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
    for path in result.pictures {
      if let cached = previous?.url(path, root: root), let bytes = try? Data(contentsOf: cached) {
        try save(path, bytes, image: true)
      } else if images, let bytes = try? await fetch(path), !bytes.isEmpty {
        try save(path, bytes, image: true)
      }
    }
    if interrupt == 3 { throw CancellationError() }
    try fm.moveItem(at: staging, to: final)
    if interrupt == 4 { throw CancellationError() }
    guard result.valid(root: root) else { throw ReaderError.unreadable }
    if interrupt == 5 { throw CancellationError() }
    return result
  }
}
