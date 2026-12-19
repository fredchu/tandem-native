import Foundation
import Network

// 測試自己開的小伺服器：書目可以在測試中途變多，不必另外開程式
nonisolated final class FakeLibrary: @unchecked Sendable {
    static let names = ["甲刊", "乙刊", "丙刊", "丁刊", "戊刊"]
    // 兩台模擬器會同時跑，埠號不能寫死
    var url: String { "http://localhost:\(listener.port!.rawValue)" }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake")
    private var extra = 0
    private var counts: [Int]

    init(counts: [Int] = [300, 200, 120, 60, 30]) throws {
        self.counts = counts
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: queue)
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let body = self.reply(path)
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                c.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
                c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in c.cancel() } // 等對方收完再關
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw CocoaError(.featureUnsupported) }
    }
    func grow(_ n: Int) { queue.sync { extra = n } }
    func stop() { listener.cancel() }

    private func reply(_ path: String) -> Data {
        let p = path.split(separator: "/").map(String.init)
        let out: Any = switch p.dropFirst().first {
        case "library": ["items": items()]
        case "item": ["id": p.last!, "kind": "md", "lang": "zh", "chapters": [["title": "章", "chars": 100]]]
        case "md": ["html": String(repeating: "<p>內文</p>", count: 40)]
        case "marks": [Any]()
        default: [String: Any]()
        }
        return try! JSONSerialization.data(withJSONObject: out)
    }
    private func items() -> [[String: Any]] {
        (0 ..< extra).map { item(0, $0, new: true) } + counts.indices.flatMap { s in (0 ..< counts[s]).map { item(s, $0, new: false) } }
    }
    private func item(_ s: Int, _ k: Int, new: Bool) -> [String: Any] {
        let day = Calendar.current.date(byAdding: .day, value: new ? 0 : -1 - k / 3, to: .now)!.formatted(.iso8601.year().month().day())
        return ["id": "\(s)\(new ? "n" : "x")\(String(format: "%06d", k))", "no": (s + 1) * 10000 + (new ? 9000 : 0) + k, "kind": "md",
                "title": "\(Self.names[s])\(new ? "新" : "")\(String(format: "%03d", k))", "author": "小林", "source": Self.names[s],
                "added": Int(Date.now.timeIntervalSince1970 * 1000) - k * 1000, "pubSort": day, "published": ["date": day, "prec": "day"], "chapters": 1, "lang": "zh"]
    }
}
