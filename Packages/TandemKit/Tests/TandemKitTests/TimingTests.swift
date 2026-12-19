import Foundation
import Testing

@testable import TandemKit

// 對示範伺服器加人工延遲量時間。先開 Tools/demo/delay.mjs，再設 TANDEM_DELAY_PORT。
@Test @MainActor func syncTimeWithDelay() async throws {
  guard let port = ProcessInfo.processInfo.environment["TANDEM_DELAY_PORT"].flatMap(Int.init)
  else { return }
  let s = LibraryStore(
    environment: .init(
      baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: Fixture().root, allowsWrites: false))
  s.wifi = true
  s.setPolicy(.init(images: .none))
  var start = Date()
  await s.refresh()
  await s.settle()
  print("耗時 文字 \(s.items.filter { $0.text == .complete }.count) 項：\(Date().timeIntervalSince(start)) 秒")
  start = Date()
  s.setPolicy(.init(images: .all))
  await s.settle()
  let images = s.records.values.reduce(0) { $0 + ($1.bundle?.files.values.filter(\.image).count ?? 0) }
  print("耗時 圖片 \(images) 張：\(Date().timeIntervalSince(start)) 秒")
  #expect(s.status.link == .online && images > 0)
}
