import SwiftUI
import TandemKit

extension EnvironmentValues {
    @Entry var openShare: (String) -> Void = { _ in }
}

// 清單長按與閱讀頁都從這裡打開同一張分享頁。狀態放這裡，打開時才不會讓整個 TabView 重畫
struct PresentsShare: ViewModifier {
    private struct Asked: Identifiable { let id: String }
    @State private var asked: Asked?
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        content
            .environment(\.openShare) { asked = Asked(id: $0) }
            .sheet(item: $asked) { ShareSheet(itemID: $0.id).environment(\.palette, palette) }
    }
}

extension ArticleShare {
    var brings: String { marks ? notes ? "帶畫線、帶備註" : "帶畫線" : "只有文章" }
}

extension ShareTrouble {
    static let locked = "這台手機現在只能看，不能建立、修改或停止分享。要改請到網頁版。"
    // 只是問現在的狀態，沒問到
    @MainActor func unknown(shared: Bool) -> String {
        switch self {
        case .refused, .disabled: words(shared: shared)
        case .offline: shared ? "沒連上伺服器，下面是上次看到的。" : "現在連不上伺服器。要連上網路才能建立分享。"
        default: shared ? "伺服器有問題，下面是上次看到的。" : "伺服器有問題，不知道這一篇有沒有分享過。等一下再試。"
        }
    }
    @MainActor func words(shared: Bool) -> String {
        switch self {
        case .offline: "現在連不上伺服器，剛才那一下沒有送出去。連上網路後請再按一次。"
        case .refused: SyncStatus.refused + "。"
        case .server: "伺服器沒有完成，分享沒有改變。等一下再試。"
        case .readOnly: Self.locked
        case .missing: "伺服器上找不到這一篇，不能分享。"
        case .disabled: "伺服器現在沒有開放分享。"
        case .changed: shared ? "別的裝置改過這個分享，下面是現在的狀態。" : "別的裝置已經停止分享這一篇，舊網址不能用了。"
        case .unsure: "送出去了，但網路斷掉，不知道有沒有成功。請重新確認。"
        }
    }
}

struct ShareSheet: View {
    let itemID: String
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var marks = true
    @State private var notes = true
    @State private var checked = false // 這次打開後，伺服器親口說過現在的狀態
    @State private var checking = true
    @State private var trouble: ShareTrouble?
    @State private var asksStop = false
    @State private var copied = false

    private var share: ArticleShare? { store.share(for: itemID) }
    private var item: LibraryItem? {
        let now = store.currentID(for: itemID)
        return store.items.first { $0.id == now }
    }
    private var locked: Bool { !store.canChangeShares || !checked || store.sharing.busy }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let trouble { problem(trouble) }
                    if let share { shared(share) }
                    else if checking { HStack(spacing: 12) { ProgressView(); Text("正在確認有沒有分享過") } }
                    else if checked { draft }
                }
                .listRowBackground(palette.field)
            }
            .foregroundStyle(palette.ink)
            .scrollContentBackground(.hidden)
            .background(palette.card)
            .navigationTitle(share == nil ? "分享" : "分享中")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } } }
        }
        .tint(palette.ink)
        .presentationDetents([.medium, .large])
        .presentationBackground(palette.card)
        .preferredColorScheme(palette.id.isDark ? .dark : .light)
        .task { await check() }
    }

    private func problem(_ trouble: ShareTrouble) -> some View {
        Section {
            Label(checked || trouble == .unsure ? trouble.words(shared: share != nil) : trouble.unknown(shared: share != nil), systemImage: "exclamationmark.triangle").accessibilityIdentifier("share.problem")
            if !checked, trouble != .disabled {
                Button("重新確認", systemImage: "arrow.clockwise") { Task { await check() } }.disabled(checking)
            }
        }
    }

    // 還沒公開：選好再按。這裡的開關只是草稿，動了也不會送出任何東西
    @ViewBuilder private var draft: some View {
        Section {
            Toggle("帶畫線", isOn: $marks)
            Toggle("帶備註", isOn: Binding { marks && notes } set: { notes = $0 }).disabled(!marks)
        } header: { name } footer: { if marks { unsent } }
        .disabled(locked)
        Section {
            Button { act { () async throws(ShareTrouble) in try await store.createShare(itemID, marks: marks, notes: notes) } } label: {
                HStack {
                    Text("建立分享網址").fontWeight(.semibold)
                    if store.sharing.busy { ProgressView() }
                }
                .frame(maxWidth: .infinity, minHeight: 30)
                .foregroundStyle(locked ? palette.ink3 : palette.card)
            }
            .disabled(locked)
            .listRowBackground(locked ? nil : palette.ink)
        } footer: {
            Text(store.canChangeShares ? "拿到網址的人不用登入就能看。按下去才會公開。" : ShareTrouble.locked).foregroundStyle(palette.ink2)
        }
    }

    @ViewBuilder private func shared(_ share: ArticleShare) -> some View {
        Section {
            Text(share.url).font(.callout).foregroundStyle(palette.blue).textSelection(.enabled).accessibilityIdentifier("share.url")
            ShareLink(item: share.message) { Label("傳給別人", systemImage: "square.and.arrow.up") }
            Button(copied ? "已複製" : "複製", systemImage: copied ? "checkmark" : "doc.on.doc") {
                UIPasteboard.general.string = share.message
                copied = true
            }
            .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(2)); copied = false } }
        } header: { name } footer: { Text("拿到網址的人不用登入就能看。").foregroundStyle(palette.ink2) }
        Section {
            Toggle("帶畫線", isOn: Binding { share.marks } set: { change(share, marks: $0, notes: share.notes) })
            Toggle("帶備註", isOn: Binding { share.marks && share.notes } set: { change(share, marks: share.marks, notes: $0) }).disabled(!share.marks)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if !store.canChangeShares { Text(ShareTrouble.locked) }
                if share.marks { unsent }
            }
            .foregroundStyle(palette.ink2)
        }
        .disabled(locked)
        Section {
            Button("停止分享", role: .destructive) { asksStop = true }.disabled(locked).foregroundStyle(locked ? palette.ink3 : .red)
                .alert("停止分享？", isPresented: $asksStop) {
                    Button("取消", role: .cancel) {}
                    Button("停止分享", role: .destructive) { act { () async throws(ShareTrouble) in try await store.stopShare(share) } }
                } message: { Text(StopWords.text) }
        }
    }

    @ViewBuilder private var name: some View {
        if let item { Text(item.title).foregroundStyle(palette.ink2).lineLimit(2).textCase(nil) }
    }
    @ViewBuilder private var unsent: some View {
        let n = store.unsentMarks(itemID)
        if n > 0 { Text("這台手機還有 \(n) 條畫線或備註的修改沒送出，送出之前對方看不到。").foregroundStyle(palette.ink2) }
    }

    private func change(_ share: ArticleShare, marks: Bool, notes: Bool) {
        act { () async throws(ShareTrouble) in try await store.changeShare(itemID, share, marks: marks, notes: notes) }
    }
    // 關掉這一頁也會做完，所以不跟著畫面取消
    private func act(_ work: @escaping () async throws(ShareTrouble) -> Void) {
        guard !store.sharing.busy else { return }
        trouble = nil
        Task {
            do throws(ShareTrouble) { try await work() } catch {
                trouble = error
                if error == .unsure { checked = false }
            }
        }
    }
    private func check() async {
        checking = true
        trouble = nil
        do throws(ShareTrouble) {
            try await store.checkShare(itemID)
            checked = true
        } catch { trouble = error }
        checking = false
    }
}

enum StopWords { static let text = "舊網址會永久失效。之後再分享，會是新的網址。" }

// 設定裡的「分享中的文章」
struct SharesList: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @State private var stopping: ArticleShare?
    @State private var trouble: ShareTrouble?
    @State private var checked = false

    var body: some View {
        let shares = store.sharing.shares
        List {
            if trouble != nil || !store.canChangeShares {
                Text(trouble.map { checked || $0 == .unsure ? $0.words(shared: true) : $0.unknown(shared: true) } ?? ShareTrouble.locked)
                    .font(.footnote).listRowBackground(palette.tape2).accessibilityIdentifier("shares.problem")
            }
            ForEach(shares) { share in
                HStack(spacing: 4) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(share.title ?? "文章已不在書庫").lineLimit(2)
                        Text(share.brings).font(.footnote).foregroundStyle(palette.tapeDim)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    ShareLink(item: share.message) { icon("square.and.arrow.up") }.accessibilityLabel("傳給別人")
                    Button { stopping = share } label: { icon("xmark.circle") }
                        .accessibilityLabel("停止分享").disabled(!store.canChangeShares || !checked || store.sharing.busy)
                }
                .buttonStyle(.borderless)
                .listRowBackground(palette.tape2)
            }
        }
        .foregroundStyle(palette.tapeInk)
        .tapeBackground()
        .overlay { if shares.isEmpty, checked { ContentUnavailableView("沒有分享中的文章", systemImage: "square.and.arrow.up", description: Text("在清單長按一篇，或打開它，就能分享。")) } }
        .navigationTitle("分享中的文章")
        .toolbarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
        .alert("停止分享？", isPresented: Binding { stopping != nil } set: { if !$0 { stopping = nil } }, presenting: stopping) { share in
            Button("取消", role: .cancel) {}
            Button("停止分享", role: .destructive) {
                Task {
                    trouble = nil
                    do throws(ShareTrouble) { try await store.stopShare(share) } catch {
                        trouble = error
                        if error == .unsure { checked = false }
                    }
                }
            }
        } message: { Text(($0.title.map { "「\($0)」的" } ?? "") + StopWords.text) }
    }

    private func icon(_ name: String) -> some View { Image(systemName: name).frame(width: 44, height: 44).contentShape(.rect) }
    private func reload() async {
        trouble = await store.refreshShares()
        checked = trouble == nil
    }
}
