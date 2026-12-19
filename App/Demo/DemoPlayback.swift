#if DEBUG
import Foundation
import TandemKit

// 示範的字幕與章節：時間會走、句子會換，但不出聲。-nocues 看沒有字幕的樣子
@MainActor enum DemoPlayback {
    static func load(_ item: LibraryItem) -> (cues: [Playback.Cue], chapters: [Playback.Chapter]) {
        let total = item.audioDuration ?? 0
        let n = max(1, item.chapters), each = total / Double(n)
        let chapters = (0 ..< n).map { Playback.Chapter(id: $0, title: names[$0 % names.count], start: Double($0) * each) }
        if CommandLine.arguments.contains("-nocues") { return ([], chapters) }
        return ((0 ..< Int(total / 6)).map { .init(id: $0, chapter: min(n - 1, Int(Double($0) * 6 / each)), start: Double($0) * 6, end: Double($0 + 1) * 6, text: lines[$0 % lines.count]) }, chapters)
    }

    // 照啟動參數擺好：-playing、-paused、-sleeping、-scrubbing、-phase 狀態、-soundConflict
    static func begin(_ p: Playback, _ items: [LibraryItem]) {
        let args = CommandLine.arguments
        guard args.contains("-playing"), let item = items.first(where: { $0.source == "Podcast" }) else { return }
        let total = item.audioDuration ?? 0
        p.play(item)
        p.seek(total * 0.42)
        if args.contains("-chapterStart"), let c = p.chapters.dropFirst(2).first { p.seek(c.start + 4) }
        if args.contains("-paused") { p.toggle() }
        if args.contains("-sleeping") { p.sleep = .at(.now + 30 * 60) }
        if args.contains("-scrubbing") { p.beginScrub(); p.moveScrub(total * 0.7) }
        if let i = args.firstIndex(of: "-phase") {
            if args[i + 1] != "preparing" { p.toggle() }
            p.staged = ["preparing": .preparing, "interrupted": .interrupted][args[i + 1]] ?? .failed(.notOnDevice)
        }
        if args.contains("-soundConflict") { Task { try? await Task.sleep(for: .seconds(2)); p.stagedConflict = RemotePosition(chapter: 3, chapterTitle: names[3], overall: 0.66, at: .now - 3600) } }
    }

    private static let names = ["漁港的早晨", "無聲手記", "午後的山路", "夜車的窗邊", "雨停以後"]
    private static let lines = [
        "天剛亮，漁港的石階還留著昨夜的雨水。", "第一艘小船靠岸，船尾拖著一串銀色的水花。", "穿著藍雨衣的阿姨，提著兩個空竹籃走來。",
        "她從船上接過一尾魚，放在磅秤上。", "燈塔旁的早餐店開始煎蛋，香味飄過了馬路，連剛睡醒的孩子也跑到門口張望，問今天能不能多加一顆蛋。",
        "一隻花貓蹲在門口，耐心看著來往的人。", "我買了兩個飯糰，沿著堤防往北走。", "風把雲吹散了，海面慢慢變成深藍色。", "遠處有人朝我揮手，原來是老同學。",
    ]
}
#endif
