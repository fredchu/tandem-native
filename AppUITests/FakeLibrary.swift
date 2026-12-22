import Foundation
import Network

// 測試自己開的小伺服器：書目可以在測試中途變多，不必另外開程式
nonisolated final class FakeLibrary: @unchecked Sendable {
    static let names = ["甲刊", "乙刊", "丙刊", "丁刊", "戊刊", "書庫"]
    // 兩台模擬器會同時跑，埠號不能寫死
    var url: String { "http://localhost:\(listener.port!.rawValue)" }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake")
    private var extra = 0
    private var progress: [String: Any]?
    private var written = 0
    private var down = false
    private var wait = 0.0
    private var code: Int?
    var brokenSound = false // 書帶聲音，但音檔抓不到
    var slowSound = 0 // 音檔抓得到，但每秒只給一塊，共這麼多塊
    var moreBooks = 0 // 書那一頁多放幾本，封面牆才捲得動
    private var soundAsks = 0
    var soundRequests: Int { queue.sync { soundAsks } }
    static let book = "b0000000000000aa" // 三章的書，後兩章永遠抓不到
    private var counts: [Int]

    init(counts: [Int] = [300, 200, 120, 60, 30]) throws {
        self.counts = counts
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: queue)
            whole(c) { text in
                let words = text.split(separator: " ", maxSplits: 2).map(String.init)
                let path = words.count > 1 ? words[1] : ""
                if words.first == "PUT", !self.down { self.written += 1 }
                if words.first == "PUT", !self.down, path.hasPrefix("/api/progress/"), let body = text.components(separatedBy: "\r\n\r\n").last,
                   let place = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] { self.places.append(place["all"] as? Double ?? -1) }
                if self.slowSound > 0, path.hasPrefix("/api/audio/") { return self.drip(c) }
                let late = words.first == "PUT" && path.hasPrefix("/api/share/") ? self.shareLate : 0
                if !self.down, self.code == nil {
                    if late > 0 { self.queue.asyncAfter(deadline: .now() + late) { self.share("PUT", path, text) } } else { self.share(words.first ?? "", path, text) }
                }
                let gone = self.down || late > 0 || path.hasPrefix("/api/audio/") || path.hasPrefix("/api/doc/\(Self.book)/") && !path.hasSuffix("/0")
                let body = self.reply(path)
                let head = "HTTP/1.1 \(self.code.map { "\($0) Refused" } ?? (gone ? "503 Service Unavailable" : "200 OK"))\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                self.queue.asyncAfter(deadline: .now() + (path.hasPrefix("/api/library") ? self.wait : 0)) {
                    c.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
                }
                c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in c.cancel() } // 等對方收完再關
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw CocoaError(.featureUnsupported) }
    }
    func grow(_ n: Int) { queue.sync { extra = n } }
    func read(on other: [String: Any]) { queue.sync { progress = other } } // 另一台讀到哪裡
    func slow(_ s: Double) { queue.sync { wait = s } } // 書目晚幾秒才回
    func answer(_ n: Int?) { queue.sync { code = n } } // 一律回這個狀態碼；nil＝恢復正常
    func cut(_ on: Bool) { queue.sync { down = on } } // 伺服器暫時壞掉
    var writes: Int { queue.sync { written } }
    private var places: [Double] = []
    var sentPlaces: [Double] { queue.sync { places } } // 收到的進度，每筆讀到全部的幾成
    func stop() { listener.cancel() }

    // 分享：規則照網頁版。sharable 開了才像有設對外網址的伺服器
    var sharable = false
    private var shares: [[String: Any]] = []
    private var shareCount = 0
    private var shareLog: [String] = []
    private var stopped = false
    private var shareLate = 0.0
    func lateShare(_ s: Double) { queue.sync { shareLate = s } } // 建立與修改先回 503，過幾秒才真的做
    var openShares: Int { queue.sync { shares.count } }
    var shareWrites: [String] { queue.sync { shareLog } } // 收到哪些公開、修改、停止
    func shared(_ title: String, marks: Bool = true, notes: Bool = true) { queue.sync { open("s\(shareCount)", title, marks, notes) } }
    private func open(_ item: String, _ title: String?, _ marks: Bool, _ notes: Bool) {
        shareCount += 1
        let code = "kT3xQ9vLm2RpZ8wYb5Nc\(shareCount)0"
        shares.insert(["code": code, "item": title == nil ? NSNull() : item, "title": title ?? NSNull(), "author": "小林", "marks": marks, "notes": notes, "s2t": false, "url": "https://read.example.com/s/" + code], at: 0)
    }
    private func share(_ method: String, _ path: String, _ text: String) {
        stopped = false
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        if method == "PUT", path.hasPrefix("/api/share/") {
            let body = text.components(separatedBy: "\r\n\r\n").dropFirst().joined()
            guard let all = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return } // 像舊版伺服器，不理會 code
            let b = all.compactMapValues { $0 as? Bool }
            shareLog.append("\(b["marks"]! ? "線" : "")\(b["notes"]! ? "註" : "")")
            if !shares.contains(where: { $0["item"] as? String == last }) { open(last, items().first { $0["id"] as? String == last }?["title"] as? String, true, true) }
            let i = shares.firstIndex { $0["item"] as? String == last }!
            for (k, v) in b { shares[i][k] = v }
        } else if method == "DELETE" {
            shareLog.append("停")
            let had = shares.count
            shares.removeAll { $0["code"] as? String == last }
            stopped = shares.count < had
        }
    }
    private func drip(_ c: NWConnection) {
        soundAsks += 1
        let piece = Data(repeating: 7, count: 100_000), n = slowSound
        c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Type: audio/mp4\r\nContent-Length: \(piece.count * n)\r\nConnection: close\r\n\r\n".utf8), completion: .idempotent)
        for i in 1 ... n {
            queue.asyncAfter(deadline: .now() + Double(i)) {
                if i < n { c.send(content: piece, completion: .idempotent) }
                else { c.send(content: piece, contentContext: .finalMessage, isComplete: true, completion: .idempotent) }
            }
        }
    }
    // 內容常比標頭晚一步到，收滿了才算
    private func whole(_ c: NWConnection, _ got: Data = Data(), then: @escaping @Sendable (String) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, end, error in
            let all = got + (data ?? Data()), text = String(decoding: all, as: UTF8.self)
            let parts = text.components(separatedBy: "\r\n\r\n")
            let size = text.firstMatch(of: /(?i)content-length: *(\d+)/).flatMap { Int($0.output.1) } ?? 0
            if end || error != nil || parts.count > 1 && parts.dropFirst().joined().utf8.count >= size { then(text) }
            else { self.whole(c, all, then: then) }
        }
    }

    private func reply(_ path: String) -> Data {
        let p = path.split(separator: "/").map(String.init)
        let out: Any = switch p.dropFirst().first {
        case "library": ["items": items()]
        case "me": ["user": "a", "publicBase": sharable ? "https://read.example.com" : ""]
        case "share": shares.first { $0["item"] as? String == p.last } ?? [:]
        case "shares": p.count > 2 ? ["ok": stopped] : shares as Any
        case "item" where p.last == Self.book: (["id": Self.book, "kind": "epub", "title": "霧中的書", "lang": "zh", "chapters": (1 ... 3).map { ["title": "第 \($0) 段路", "chars": 600] as [String: Any] }] as [String: Any]).merging(brokenSound || slowSound > 0 ? ["audio": sound] : [:]) { $1 }
        case "doc": ["html": String(repeating: "<p>霧裡只看得見前面三步。</p>", count: 40), "styles": [String](), "inline": "", "bodyClass": ""]
        case "progress": p.last == "history" ? [Any]() : progress ?? NSNull()
        case "item": ["id": p.last!, "kind": "md", "lang": "zh", "chapters": [["title": "章", "chars": 100]]]
        case "md": ["html": String(repeating: "<p>內文</p>", count: 40)]
        case "marks": [Any]()
        default: [String: Any]()
        }
        return try! JSONSerialization.data(withJSONObject: out, options: .fragmentsAllowed)
    }
    private var sound: [String: Any] { ["id": "a0000000000000aa", "title": "霧中的書", "duration": 180, "cues": 0, "lang": "zh", "url": "/api/audio/a0000000000000aa.m4a?v=1", "vtt": "/api/vtt/a0000000000000aa", "cueMap": [Any](), "alignRate": 1] }
    private func items() -> [[String: Any]] {
        [(["progress": progress ?? NSNull(), "id": Self.book, "no": 90000, "kind": "epub", "title": "霧中的書", "author": "小林", "source": "書庫", "added": 1_700_000_000_000, "chapters": 3, "lang": "zh"] as [String: Any]).merging(brokenSound || slowSound > 0 ? ["audio": sound] : [:]) { $1 }]
            + (0 ..< moreBooks).map { item(5, $0, new: false).merging(["kind": "epub", "title": "書\($0)", "source": $0 % 2 == 0 ? "書庫" : "書庫二"]) { $1 } }
            + (0 ..< extra).map { item(0, $0, new: true) } + counts.indices.flatMap { s in (0 ..< counts[s]).map { item(s, $0, new: false) } }
    }
    private func item(_ s: Int, _ k: Int, new: Bool) -> [String: Any] {
        let day = Calendar.current.date(byAdding: .day, value: new ? 0 : -1 - k / 3, to: .now)!.formatted(.iso8601.year().month().day())
        return ["id": "\(s)\(new ? "n" : "x")\(String(format: "%06d", k))", "no": (s + 1) * 10000 + (new ? 9000 : 0) + k, "kind": "md",
                "title": "\(Self.names[s])\(new ? "新" : "")\(String(format: "%03d", k))", "author": "小林", "source": Self.names[s],
                "added": Int(Date.now.timeIntervalSince1970 * 1000) - k * 1000, "pubSort": day, "published": ["date": day, "prec": "day"], "chapters": 1, "lang": "zh"]
    }
}
