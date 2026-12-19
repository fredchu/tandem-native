import Foundation
import Testing

@testable import TandemKit

@MainActor @Suite struct PlaybackTests {
  typealias P = PlaybackController
  // 示範模式：不出聲，狀態照樣會動。第 1 章沒有聲音，所以不列。
  func demo() -> P {
    var item = LibraryItem(id: "a", kind: .epub, title: "書", source: "書庫", added: .now)
    item.audioDuration = 60
    item.progress = 0.5
    return LibraryStore.preview([item]) { _ in
      (
        (0..<6).map { P.Cue(id: $0, chapter: $0 < 3 ? 0 : 2, start: Double($0) * 10, end: Double($0) * 10 + 10, text: "第\($0)句") },
        [P.Chapter(id: 0, title: "一", start: 0), P.Chapter(id: 2, title: "三", start: 30)]
      )
    }.playback
  }
  @Test func previewPlaysWithoutSound() async throws {
    let p = demo()
    p.play("a")
    #expect(p.isPlaying && p.isCurrent("a") && p.elapsed == 30 && p.chapterIndex == 2)
    #expect(p.cues.map(\.id) == [3, 4, 5] && p.cue(at: 12)?.id == 1)
    try await Task.sleep(for: .milliseconds(700))
    #expect(p.elapsed > 30 && p.elapsed < 31)
    p.step(chapter: -1)
    #expect(p.elapsed == 0 && p.chapterIndex == 0)
    p.skip(-15)
    #expect(p.elapsed == 0)
    p.toggle()
    #expect(p.phase == .paused)
    p.stop()
    #expect(p.phase == .idle && p.itemID == nil)
  }
}
