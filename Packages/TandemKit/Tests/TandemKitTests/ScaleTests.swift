import Foundation
import Synchronization
import Testing

@testable import TandemKit

// 真實規模的離線與斷線。平常不跑；由 Tools/demo/scale.sh 指定角色，途中真的強制結束整個程式。
@MainActor struct ScaleTests {
  nonisolated static let env = ProcessInfo.processInfo.environment
  nonisolated static var role: String? { env["TANDEM_SCALE_ROLE"] }
  let root = URL(fileURLWithPath: env["TANDEM_SCALE_ROOT"] ?? "/dev/null")
  func store(online: Bool) -> LibraryStore {
    let s = LibraryStore(
      environment: .init(
        baseURL: URL(string: "http://127.0.0.1:\(Self.env["TANDEM_SCALE_PORT"] ?? "18787")")!, root: root, allowsWrites: true))
    if !online { s.fetch = { _ in throw URLError(.notConnectedToInternet) } }
    s.wifi = true
    s.setPolicy(.init(images: .all))
    return s
  }
  // 總控腳本讀這個檔，才知道要結束哪一個程式。印出來的字會晚到，不能靠它。
  func pid() {
    try? "\(getpid())".write(toFile: root.path + ".pid", atomically: true, encoding: .utf8)
  }
  func say(_ text: String) {
    print("規模｜" + text)
    fflush(stdout)
  }

  @Test(.enabled(if: role == "sync")) func sync() async {
    let s = store(online: true)
    pid()
    let start = Date()
    let done = await s.backgroundUpdate()
    say("同步結束 \(done) 已存 \(s.items.filter { $0.text == .complete }.count)／\(s.items.count) 用 \(Int(Date().timeIntervalSince(start))) 秒 狀態 \(s.status.link)")
  }

  // 資料庫說存好的，檔案一定要在、要讀得出內文。看的是 App 自己檢查修正之前的原始狀態。
  @Test(.enabled(if: role == "check")) func check() async throws {
    let rows = try await Disk(root: root).load()
    var bad = [String](), complete = 0, images = 0
    for row in rows {
      guard let content = row.bundle else {
        if row.text == .complete || row.text == .partial { bad.append(row.entry.id + " 標示已存但沒有登記內容") }
        continue
      }
      if !content.valid(root: root) { bad.append(row.entry.id + " 少了文字檔") }
      if !content.valid(root: root, images: true) { bad.append(row.entry.id + " 少了圖檔") }
      images += content.files.values.filter(\.image).count
      for (path, _) in content.files where path.hasPrefix("/api/md/") || path.hasPrefix("/api/doc/") {
        let data = content.url(path, root: root).flatMap { try? Data(contentsOf: $0) } ?? Data()
        let html = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["html"] as? String ?? ""
        if html.count < 50 { bad.append(row.entry.id + " 內文讀不出來 " + path) }
      }
      if row.text == .complete { complete += 1 }
    }
    say("檢查 \(rows.count) 項，已存 \(complete)，圖 \(images) 張，有問題 \(bad.count)")
    #expect(bad.isEmpty, "\(bad.prefix(5))")
  }

  // 沒網路時讀 20 篇，存下進度就被強制結束。
  @Test(.enabled(if: role == "write")) func write() async {
    let s = store(online: false)
    await s.refresh()
    let base = Int64(Date().timeIntervalSince1970 * 1000)
    for (n, item) in s.items.filter({ $0.kind == .md }).prefix(20).enumerated() {
      for step in 1...3 {  // 同一篇捲三次，只該送最後一次
        s.read(item.id, Position(ch: 0, off: n * 10 + step, all: Double(step) / 10, at: base + Int64(n * 10 + step)))
      }
    }
    say("離線寫完 \(s.status.pendingWrites)")
    pid()
    try? await Task.sleep(for: .seconds(600))
  }
  @Test(.enabled(if: role == "send")) func send() async {
    let s = store(online: true)
    _ = await s.backgroundUpdate()
    let mine = s.records.values.filter { $0.local != nil }.map { "\($0.entry.id)=\($0.local!.off ?? -1)" }.sorted()
    say("送完，還在等 \(s.status.pendingWrites)，送不出去 \(s.status.deadWrites)，衝突 \(s.records.values.filter { $0.conflict != nil }.count)")
    say("手機上｜" + mine.joined(separator: ","))
    #expect(s.status.pendingWrites == 0 && s.status.deadWrites == 0)
  }

  // 主畫面一次最久卡多久。資料夾要先用另一台同步好，這樣這次更新每一項都要改。
  @Test(.enabled(if: role == "stall")) func stall() async throws {
    let s = store(online: true)
    let pulse = Pulse()
    pulse.start()
    func step(_ name: String, _ work: () async throws -> Void) async rethrows {
      _ = await pulse.take()
      try await work()
      say("\(name)：最久卡 \(Int(await pulse.take())) 毫秒")
    }
    try await step("什麼都不做") { try await Task.sleep(for: .seconds(1)) }
    try await step("打開書櫃") { try await s.open() }
    await step("開機檢查") { await s.settle() }
    let old = s.records
    await step("更新書目 \(s.items.count) 項") { await s.refresh() }
    say("其中真的改到 \(s.records.filter { old[$0.key]?.entry != $0.value.entry }.count) 項")
    await step("補內容") { await s.settle() }
    await step("捲動記進度 50 次") {
      for n in 0..<50 { s.read(s.items[n].id, Position(ch: 0, off: n, all: 0.5, at: 1)) }
    }
    let full = s.records.values.filter { !($0.bundle?.files.values.filter(\.image).isEmpty ?? true) }.count
    await step("清掉 \(full) 篇的圖") {
      s.setPolicy(.init(images: .none, limitBytes: 0))
      await s.evict()
    }
    pulse.stop()
  }
  final class Pulse: Sendable {
    private let worst = Mutex(0.0), on = Mutex(true)
    func start() {
      Thread.detachNewThread { [self] in
        while on.withLock({ $0 }) {
          let start = Date()
          let back = DispatchSemaphore(value: 0)
          DispatchQueue.main.async { back.signal() }
          back.wait()
          let ms = Date().timeIntervalSince(start) * 1000
          worst.withLock { $0 = max($0, ms) }
          Thread.sleep(forTimeInterval: 0.005)
        }
      }
    }
    func stop() { on.withLock { $0 = false } }
    func take() async -> Double {
      try? await Task.sleep(for: .milliseconds(30))
      return worst.withLock { defer { $0 = 0 }; return $0 }
    }
  }
}
