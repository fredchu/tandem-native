import SwiftUI
import TandemKit

// 標題底下那一行。平常不說話，有事才出現；清單照樣能用，不跳警告
struct StatusLine: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    @State private var free: Int64?

    var body: some View {
        // 書櫃還是空的時候，畫面中間已經在說同一件事
        let words = store.items.isEmpty ? "" : store.status.line(store.items, free: free)
        Group {
            if !words.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    if store.status.link == .offline { StateMark(kind: .noNetwork).accessibilityHidden(true) }
                    Text(words).fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote).foregroundStyle(palette.tapeInk)
                .padding(.horizontal).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading).background(palette.tape)
                .accessibilityElement(children: .combine)
            }
        }
        .task(id: "\(phase)\(store.status.phase == .idle)") { free = await Space.free() }
    }
}

enum Space {
    static let tight: Int64 = 500_000_000 // 剩不到這麼多就先講，圖多的文章一篇就要好幾 MB
    static let gone: Int64 = 50_000_000 // 剩這麼少，連一篇都可能存不進去
    @concurrent static func free() async -> Int64? {
        #if DEBUG
        if CommandLine.arguments.contains("-lowSpace") { return 300_000_000 }
        if CommandLine.arguments.contains("-noSpace") { return 10_000_000 }
        #endif
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

extension SyncStatus {
    func line(_ items: [LibraryItem], free: Int64? = nil) -> String {
        // 連不上時本來就存不進新文章，先說連不上
        if let free, free < Space.tight, trouble.isEmpty { return "\(Device.name)空間快滿了，只剩 \(free.formatted(.byteCount(style: .file)))。新的文章可能存不進來" }
        if case .texts = phase {
            let auto = items.filter(\.autoText), done = auto.count { $0.text == .complete }
            if done * 10 < auto.count * 9 { return "正在把書櫃搬進\(Device.name) \(done)／\(auto.count)" }
        }
        return trouble
    }

    // 清單分頁只講連不上，放在標題的副標，出現或消失都不會推動清單
    var trouble: String {
        let when = lastSuccess.map { $0.formatted(.dateTime.month(.defaultDigits).day().hour().minute()) }
        return switch link {
        case .offline: when.map { "沒網路，顯示 \($0) 的書櫃" } ?? "沒網路"
        case .unauthorized: Self.refused
        case .serverError: when.map { "伺服器有問題，顯示 \($0) 的書櫃" } ?? "伺服器有問題，等一下再試"
        default: ""
        }
    }
}

extension SyncStatus { static let refused = "伺服器不認得\(Device.this("支"))，請確認 Tailscale 有打開" }

extension Date {
    // 系統寫成「1小時前」，數字和中文之間補空格
    var ago: String { formatted(.relative(presentation: .named)).replacing(/(\d)(?=\p{Han})/) { $0.output.1 + " " } }
}

extension RemotePosition {
    func words(chapters: Int) -> String {
        "\(at.ago)讀到\(chapterTitle.isEmpty || chapters < 2 ? "" : "「\(chapterTitle)」，")整本的 \(Int((overall * 100).rounded()))%。"
    }
}

extension EnvironmentValues {
    @Entry var showAll: (() -> Void)? // 開著「只看手機裡的」時，關掉它
}
