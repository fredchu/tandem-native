import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 書櫃、清單用的封面：伺服器給的封面網址抓一次就存在手機，之後（包括離線）都用存的。
// 同一個網址只抓一次：來源標誌很多篇共用同一張。存縮好的小圖，不存原圖；超過上限先丟最早存的。
// 抓不到就回 nil，畫面顯示條紋佔位，不轉圈、不報錯；一分鐘內不再試同一張。
@MainActor final class Covers {
  static let limitBytes: Int64 = 60_000_000
  nonisolated static let pixels = 540  // 封面牆一格約 120 點寬、三倍螢幕，長邊 540 夠用
  let dir: URL
  private let gate = Gate()  // 同時最多抓四張
  private var running = Set<String>()
  private var waiters = [String: [CheckedContinuation<Void, Never>]]()
  private var failed = [String: Date]()
  private var total: Int64?
  init(dir: URL) { self.dir = dir }

  func place(_ path: String) -> URL {
    let name = SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    return dir.appending(path: name + ".jpg")
  }

  func file(_ path: String, _ fetch: @escaping Fetch) async -> URL? {
    let f = place(path)
    if FileManager.default.fileExists(atPath: f.path) { return f }
    if let at = failed[path], Date().timeIntervalSince(at) < 60 { return nil }
    if running.contains(path) {
      await withCheckedContinuation { waiters[path, default: []].append($0) }
      if FileManager.default.fileExists(atPath: f.path) { return f }
      // 先來的那一列捲走了、沒抓完：還要看的自己接著抓
      return Task.isCancelled || failed[path] != nil ? nil : await file(path, fetch)
    }
    running.insert(path)
    defer {
      running.remove(path)
      waiters.removeValue(forKey: path)?.forEach { $0.resume() }
    }
    do {
      let data = try await gate.run(path, fetch)
      guard let small = await Task.detached(operation: { Self.shrink(data) }).value else {
        failed[path] = Date()
        return nil
      }
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try small.write(to: f, options: .atomic)
      keepUnderLimit(adding: Int64(small.count))
      return f
    } catch {
      if !(error is CancellationError) { failed[path] = Date() }
      return nil
    }
  }

  nonisolated static func shrink(_ data: Data) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
  }

  // 每張幾十 KB，上限約可放兩千張。超過就從最早存的丟到剩八成
  private func keepUnderLimit(adding bytes: Int64) {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
    func list() -> [(url: URL, size: Int64, at: Date)] {
      ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []).map {
        let v = try? $0.resourceValues(forKeys: Set(keys))
        return ($0, Int64(v?.fileSize ?? 0), v?.creationDate ?? .distantPast)
      }
    }
    if let t = total { total = t + bytes } else { total = list().reduce(0) { $0 + $1.size } }
    guard var t = total, t > Self.limitBytes else { return }
    for one in list().sorted(by: { $0.at < $1.at }) where t > Self.limitBytes * 8 / 10 {
      if (try? fm.removeItem(at: one.url)) != nil { t -= one.size }
    }
    total = t
  }
}
