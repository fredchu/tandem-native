import Foundation
import Testing
import TandemKit
@testable import TandemNative

@MainActor struct PlaybackTests {
    private func make() -> Playback {
        var item = LibraryItem(id: "0011223344556677", no: 1, kind: .epub, title: "測試", author: "", source: "測試", added: .now)
        item.audioDuration = 1000
        let store = LibraryStore.preview([item]) { _ in
            ((0 ..< 100).map { .init(id: $0, chapter: $0 / 25, start: Double($0) * 10, end: Double($0 + 1) * 10, text: "第 \($0) 句") },
             (0 ..< 4).map { .init(id: $0, title: "第 \($0) 章", start: Double($0) * 250) })
        }
        let p = Playback(store.playback)
        p.play(item)
        p.toggle()
        return p
    }

    // 拉到別章時，句子也要換成那一章的；放開前聲音還在原處
    @Test func previewCrossesChapters() {
        let p = make()
        #expect(p.cues.map(\.id) == Array(0 ..< 25))
        p.beginScrub()
        p.moveScrub(600)
        #expect(p.cues.map(\.id) == Array(50 ..< 75))
        #expect(p.chapter(at: p.elapsed)?.id == 0)
    }

    @Test func problemsSayWhatToDo() {
        #expect(Playback.words(.notOnDevice, .offline).contains("沒有網路"))
        #expect(Playback.words(.notOnDevice, .unauthorized).contains("Tailscale"))
        #expect(Playback.words(.missing, .online).contains("沒有聲音"))
        #expect(Playback.words(.unreadable, .online).contains("壞了"))
        #expect(Playback.brief(.notOnDevice, .offline) == "沒網路，聲音沒存")
        let there = RemotePosition(chapter: 3, chapterTitle: "夜車的窗邊", overall: 0.66, at: .now - 3600)
        #expect(there.words(chapters: 5) == "1 小時前讀到「夜車的窗邊」，整本的 66%。")
        #expect(there.words(chapters: 1) == "1 小時前讀到整本的 66%。")
    }

    @Test func soundKeySaysWhatItDoes() {
        #expect(Playback.soundWords(current: false, playing: false) == "開始聽")
        #expect(Playback.soundWords(current: true, playing: true) == "正在聽")
        #expect(Playback.soundWords(current: true, playing: false) == "正在聽，已暫停")
    }

    // 「回到剛才的位置」：平常時間到就收；旁白開著就留著並講一聲，關掉旁白後才收
    @Test func wayBackWaitsForVoiceOver() async {
        for spoken in [false, true] {
            let p = make()
            var on = spoken, said: [String] = []
            p.voiceOver = { on }; p.say = { said.append($0) }; p.offerLasts = .milliseconds(50)
            p.seek(100)
            p.beginScrub(); p.moveScrub(600); p.endScrub()
            #expect(said.count == (spoken ? 1 : 0))
            #expect(p.returnPoint != nil)
            try? await Task.sleep(for: .milliseconds(600))
            #expect((p.returnPoint != nil) == spoken)
            on = false
            try? await Task.sleep(for: .milliseconds(600))
            #expect(p.returnPoint == nil)
        }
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

    @Test func sleepShowsWhatIsLeft() {
        let p = make(), now = Date.now
        p.sleep = .at(now + 61)
        #expect(p.sleepWords(at: now) == "2 分")
        p.sleep = .chapterEnd
        #expect(p.sleepWords(at: now) == "這章唸完")
        p.sleep = nil
        #expect(p.sleepWords(at: now) == nil)
    }

    @Test func clockReadsAsTime() {
        #expect(Playback.clock(6601) == "1:50:01")
        #expect(Playback.clock(65) == "1:05")
        #expect(Playback.rateWords(1) == "1×")
        #expect(Playback.rateWords(1.25) == "1.25×")
    }
}
