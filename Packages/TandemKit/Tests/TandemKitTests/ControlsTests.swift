#if os(iOS)
  import AVFoundation
  import MediaPlayer
  import Testing
  import UIKit

  @testable import TandemKit

  @MainActor @Suite(.serialized) struct ControlsTests {
    let playback = PlaybackController(player: nil)
    func info(_ id: String, _ title: String, cover: URL? = nil) -> SystemControls.Info {
      .init(
        id: id, number: 12, title: title, source: "晨讀", chapter: title, duration: 60, elapsed: 0, rate: 1,
        playing: false, cover: cover)
    }
    func shown() throws -> UIImage {
      let art = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork
      return try #require(art?.image(at: CGSize(width: 600, height: 600)))
    }
    // 沒有書封、書封檔壞了，都要有圖，而且每一篇看得出不同。
    @Test func lockScreenAlwaysHasAPicture() throws {
      let system = SystemControls(playback)
      system.show(info("000000000000aaaa", "短題"))
      let first = try shown()
      #expect(first.size.width == first.size.height && first.size.width >= 600)
      system.show(info("000000010000bbbb", String(repeating: "很長的標題", count: 20)))
      let second = try shown()
      #expect(first.pngData() != second.pngData())
      system.show(info("000000000000aaaa", "短題", cover: URL(fileURLWithPath: "/沒有這個檔.jpg")))
      #expect(try shown().pngData() == first.pngData())
      for (name, image) in [("短", first), ("長", second)] {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tape-\(name).png")
        try image.pngData()?.write(to: file)
        print("卡帶圖 \(file.path)")
      }
      system.show(nil)
    }
    // 設計稿：長時間口語內容。
    @Test func soundIsLongSpokenContent() {
      _ = SystemControls(playback)
      let session = AVAudioSession.sharedInstance()
      #expect(session.category == .playback && session.mode == .spokenAudio)
      #expect(session.routeSharingPolicy == .longFormAudio)
    }
  }
#endif
