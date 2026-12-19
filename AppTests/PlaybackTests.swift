import Foundation
import Testing
import TandemKit
@testable import TandemNative

@MainActor struct PlaybackTests {
    private func make() -> Playback {
        let p = Playback(enabled: true) { _ in
            ((0 ..< 100).map { .init(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10, text: "第 \($0) 句") },
             (0 ..< 4).map { .init(id: $0, title: "第 \($0) 章", start: Double($0) * 250) })
        }
        var item = LibraryItem(id: "0011223344556677", no: 1, kind: .epub, title: "測試", author: "", source: "測試", added: .now)
        item.audioDuration = 1000
        p.play(item)
        p.toggle()
        return p
    }

    @Test func draggingOnlyPreviewsThenOffersWayBack() {
        let p = make()
        p.seek(100)
        p.beginScrub()
        p.moveScrub(600)
        #expect(p.elapsed == 100)
        #expect(p.cue(at: p.shown)?.id == 60)
        p.endScrub()
        #expect(p.elapsed == 600)
        p.goBack()
        #expect(p.elapsed == 100)
        #expect(p.returnPoint == nil)
    }

    @Test func voiceOverAdjustmentSeeksDirectly() {
        let p = make()
        p.moveScrub(300)
        #expect(p.elapsed == 300)
        #expect(p.scrub == nil)
    }

    @Test func skipStaysInsideAndChaptersStep() {
        let p = make()
        p.skip(-15)
        #expect(p.elapsed == 0)
        p.step(chapter: 1)
        #expect(p.elapsed == 250)
        p.seek(990); p.skip(30)
        #expect(p.elapsed == 1000)
        p.step(chapter: 1)
        #expect(p.elapsed == 1000)
    }

    @Test func sleepStopsAtTimeOrChapterEnd() {
        let p = make(), now = Date(timeIntervalSince1970: 1000)
        p.toggle()
        p.sleep = .at(now + 61)
        #expect(p.sleepWords(at: now) == "2 分")
        p.tick(1, now: now)
        #expect(p.isPlaying)
        p.tick(1, now: now + 61)
        #expect(!p.isPlaying && p.sleep == nil)
        p.seek(249.5); p.toggle(); p.sleep = .chapterEnd
        p.tick(1, now: now)
        #expect(!p.isPlaying)
    }

    @Test func clockReadsAsTime() {
        #expect(Playback.clock(6601) == "1:50:01")
        #expect(Playback.clock(65) == "1:05")
        #expect(Playback.rateWords(1) == "1×")
        #expect(Playback.rateWords(1.25) == "1.25×")
    }
}
