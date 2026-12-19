import Foundation
import Testing

@testable import TandemKit

#if os(macOS)
  // 真的把空間塞滿：另外掛一顆很小的磁碟當書庫。
  // 掛載與塞檔都不在主執行緒做，免得拖慢同時在跑的計時測試。
  struct SmallDisk: Sendable {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("small-" + UUID().uuidString)
    var root: URL { home.appendingPathComponent("disk") }
    @concurrent static func make(megabytes: Int) async throws -> SmallDisk {
      let disk = SmallDisk()
      try disk.mount(megabytes)
      return disk
    }
    private func mount(_ megabytes: Int) throws {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try run("create", "-size", "\(megabytes)m", "-fs", "HFS+", "-volname", "small", "-quiet", image)
      try run("attach", "-nobrowse", "-quiet", "-mountpoint", root.path, image)
    }
    private var image: String { home.appendingPathComponent("a.dmg").path }
    @concurrent func close() async { try? run("detach", "-force", "-quiet", root.path) }
    // 一直寫到寫不進去為止
    @concurrent func fillUp() async throws {
      let url = root.appendingPathComponent("filler")
      FileManager.default.createFile(atPath: url.path, contents: nil)
      let file = try FileHandle(forWritingTo: url)
      for size in [1 << 20, 1 << 12, 512] {
        while (try? file.write(contentsOf: Data(count: size))) != nil {}
      }
      try? file.close()
    }
    func empty() throws { try FileManager.default.removeItem(at: root.appendingPathComponent("filler")) }
    private func run(_ arguments: String...) throws {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
      p.arguments = arguments
      try p.run()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
  }

  @MainActor @Suite(.serialized) struct FullDiskTests {
    let server = Server()
    func store(_ disk: SmallDisk) -> LibraryStore {
      let s = LibraryStore(
        environment: .init(baseURL: URL(string: "http://127.0.0.1:1")!, root: disk.root, allowsWrites: false))
      s.fetch = { [server] in try await server.get($0) }
      return s
    }
    // 四篇都放不下：不是內文壞掉，也不是伺服器的問題。騰出空間後下次更新就補齊。
    @Test func articleThatDoesNotFitIsNotBroken() async throws {
      let disk = try await SmallDisk.make(megabytes: 2)
      await server.set(ids: ["a", "b", "c", "d"], pictures: [])
      await server.set(text: String(repeating: "字", count: 1_000_000), image: Data())
      let s = store(disk)
      _ = await s.backgroundUpdate()
      #expect(s.items.map(\.text) == Array(repeating: .none, count: 4))
      #expect(s.status.link == .online)
      #expect(s.records.values.allSatisfy { $0.textRetry == nil })
      await #expect(throws: ReaderError.noSpace) { _ = try await s.openReader("a") }
      await #expect(throws: ReaderError.noSpace) { _ = try await s.sound("a") }
      #expect(s.items.allSatisfy { $0.text != .failed })
      await server.set(text: "<p>短的</p>", image: Data())
      _ = await s.backgroundUpdate()
      #expect(s.items.map(\.text) == Array(repeating: .complete, count: 4))
      await disk.close()
    }
    // 空間滿了但也沒網路：先講沒網路那種，騰空間也沒用。
    @Test func offlineComesBeforeFull() async throws {
      let disk = try await SmallDisk.make(megabytes: 2)
      await server.set(ids: ["a"], pictures: [])
      await server.set(text: String(repeating: "字", count: 1_000_000), image: Data())
      let s = store(disk)
      _ = await s.backgroundUpdate()
      s.fetch = { _ in throw URLError(.notConnectedToInternet) }
      await #expect(throws: ReaderError.notOnDevice) { _ = try await s.openReader("a") }
      await disk.close()
    }
    // 存不進去但空間還很多（例如資料夾暫時不准寫）：不可以叫人去騰空間。
    @Test func cannotSaveButNotFull() async throws {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      await server.set(ids: ["a"], pictures: [])
      let s = LibraryStore(
        environment: .init(baseURL: URL(string: "http://127.0.0.1:1")!, root: root, allowsWrites: false))
      let content = root.appendingPathComponent("content").path
      try FileManager.default.createDirectory(atPath: content, withIntermediateDirectories: true)
      try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: content)
      s.fetch = { [server] in try await server.get($0) }
      _ = await s.backgroundUpdate()
      #expect(s.items.map(\.text) == [.none])
      await #expect(throws: ReaderError.notOnDevice) { _ = try await s.openReader("a") }
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: content)
    }
    // 全滿時把上限調低：一定要清得出空間，不然人沒有別的辦法。
    @Test func lowerLimitFreesAFullPhone() async throws {
      let disk = try await SmallDisk.make(megabytes: 4)
      await server.set(ids: ["a"])
      await server.set(text: "<p>內文</p>", image: Data(count: 1_000_000))
      let s = store(disk)
      s.wifi = true
      s.setPolicy(.init(images: .all))
      _ = await s.backgroundUpdate()
      let picture = try #require(s.records["a"]?.bundle?.url("/api/img/a-1.png", root: disk.root))
      try await disk.fillUp()
      s.setPolicy(.init(images: .all, limitBytes: 0))
      await s.settle()
      await s.evict()
      #expect(!FileManager.default.fileExists(atPath: picture.path))
      #expect(s.items[0].images != .complete && s.items[0].text == .complete)
      await disk.close()
    }
    // 圖放不下：不算壞掉，內文照樣能讀。
    @Test func pictureThatDoesNotFitIsNotBroken() async throws {
      let disk = try await SmallDisk.make(megabytes: 2)
      await server.set(ids: ["a"])
      await server.set(text: "<p>內文</p>", image: Data(count: 3_000_000))
      let s = store(disk)
      s.wifi = true
      s.setPolicy(.init(images: .all))
      _ = await s.backgroundUpdate()
      #expect(s.items[0].text == .complete && s.status.link == .online)
      #expect(s.records["a"]?.bundle?.broken == nil && s.records["a"]?.imageRetry == nil)
      await server.set(text: "<p>內文</p>", image: Data(count: 1000))
      _ = await s.backgroundUpdate()
      #expect(s.items[0].images == .complete)
      await disk.close()
    }
    // 一點空間都不剩，連記錄都寫不進去：已存的照樣能讀，不怪伺服器；騰出空間就恢復。
    @Test func nothingLeftAtAll() async throws {
      let disk = try await SmallDisk.make(megabytes: 4)
      await server.set(ids: ["a"], pictures: [])
      let s = store(disk)
      _ = await s.backgroundUpdate()
      try await disk.fillUp()
      await server.set(ids: ["a"] + (0..<60).map { "n\($0)" })
      _ = await s.backgroundUpdate()
      #expect(s.status.link == .online)
      #expect(s.items.allSatisfy { $0.text != .failed })
      let session = try await s.openReader("a")
      await session.close()
      try disk.empty()
      _ = await s.backgroundUpdate()
      #expect(s.items.count == 61 && s.items.allSatisfy { $0.text == .complete })
      await disk.close()
    }
  }
#endif
