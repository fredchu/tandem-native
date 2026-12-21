import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import TandemKit

// 一張 300×450 的純色圖，當伺服器給的封面
private let picture: Data = {
  let ctx = CGContext(
    data: nil, width: 300, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.setFillColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)
  ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 450))
  let out = NSMutableData()
  let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
  CGImageDestinationFinalize(dest)
  return out as Data
}()

private func item(_ id: String, cover: String?) -> LibraryItem {
  var v = LibraryItem(id: id, kind: .md, title: id, source: "日記", added: Date(timeIntervalSince1970: 0))
  v.coverPath = cover
  return v
}

@MainActor struct CoverTests {
  let f = Fixture()

  @Test func sameAddressFetchedOnce() async throws {
    let s = f.store()
    let asked = Mutex([String]())
    s.fetch = { path in
      asked.withLock { $0.append(path) }
      try await Task.sleep(for: .milliseconds(50))  // 讓幾列同時來要
      return picture
    }
    let rows = (0..<6).map { item("a\($0)", cover: "/api/source-cover/日記") }
    let tasks = rows.map { r in Task { await s.cover(for: r) } }  // 六列同時來要同一張
    var files = [URL?]()
    for t in tasks { files.append(await t.value) }
    #expect(files.allSatisfy { $0 != nil })
    #expect(Set(files).count == 1)
    _ = await s.cover(for: item("b", cover: "/api/source-cover/日記"))
    #expect(asked.withLock { $0 } == ["/api/source-cover/日記"])
    // 存的是縮過的 JPEG
    let saved = try Data(contentsOf: #require(files[0]))
    #expect(saved.count > 0)
    let src = try #require(CGImageSourceCreateWithData(saved as CFData, nil))
    #expect(CGImageSourceGetType(src) as String? == UTType.jpeg.identifier)
  }

  @Test func offlineUsesSavedCover() async throws {
    let first = f.store()
    first.fetch = { _ in picture }
    let saved = try #require(await first.cover(for: item("a", cover: "/api/cover/a")))
    let next = f.store()  // 同一個資料夾，重開 App
    let asked = Mutex(0)
    next.fetch = { _ in
      asked.withLock { $0 += 1 }
      throw URLError(.notConnectedToInternet)
    }
    #expect(await next.cover(for: item("a", cover: "/api/cover/a")) == saved)
    #expect(asked.withLock { $0 } == 0)
  }

  @Test func failureGivesPlaceholder() async {
    let s = f.store()
    let asked = Mutex(0)
    s.fetch = { path in
      asked.withLock { $0 += 1 }
      if path == "/api/cover/broken" { return Data("不是圖".utf8) }
      throw HTTPFailure(code: 404)
    }
    #expect(await s.cover(for: item("a", cover: "/api/cover/gone")) == nil)
    #expect(await s.cover(for: item("b", cover: "/api/cover/broken")) == nil)
    #expect(await s.cover(for: item("c", cover: nil)) == nil)
    // 剛失敗的不會一捲回來就再抓
    #expect(await s.cover(for: item("a", cover: "/api/cover/gone")) == nil)
    #expect(asked.withLock { $0 } == 2)
  }

  @Test func libraryGivesCoverAddress() throws {
    let good = try JSONDecoder().decode(
      Entry.self, from: Data(#"{"id":"a","kind":"md","title":"甲","source":"日記","coverUrl":"/api/cover/a"}"#.utf8))
    #expect(Record(entry: good, firstSeen: .now).item.coverPath == "/api/cover/a")
    // 看不懂只丟那一格，整項照樣留著
    let odd = try JSONDecoder().decode(
      Entry.self, from: Data(#"{"id":"b","kind":"md","title":"乙","source":"日記","coverUrl":12}"#.utf8))
    #expect(odd.coverUrl == nil && odd.title == "乙")
  }

  @Test func savedContentCoverComesFirst() async {
    let s = f.store()
    s.fetch = { _ in Issue.record("有內文包的封面就不該再抓"); return picture }
    var v = item("a", cover: "/api/cover/a")
    v.coverFile = URL(fileURLWithPath: "/tmp/內文包封面.jpg")
    #expect(await s.cover(for: v) == v.coverFile)
  }
}
