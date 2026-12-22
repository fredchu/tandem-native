import SwiftUI
import TandemKit

extension Palette {
    // 表單格子上的紅字。系統紅在卡帶、牛皮紙、藍帶都不到 4.5
    var danger: Color { Color(hex: id.isDark ? 0xFF6165 : 0xB3261E) }
}

struct MarkDraft: Identifiable {
    let id = UUID()
    let mark: ReaderMark?
    let selection: ReaderSelection?
    var failure = false

    init(_ mark: ReaderMark) {
        self.mark = mark
        selection = nil
    }
    init(_ selection: ReaderSelection, failure: Bool = false) {
        mark = nil
        self.selection = selection
        self.failure = failure
    }
}

extension ReaderSession {
    func connectMarks(store: LibraryStore, draft: Binding<MarkDraft?>) {
        let id = item.id
        onSelection = { selection, action in
            switch action {
            case .highlight:
                do { try store.addMark(id, selection: selection) }
                catch { draft.wrappedValue = MarkDraft(selection, failure: true) }
            case .note:
                draft.wrappedValue = MarkDraft(selection)
            }
        }
        onMarkTap = { draft.wrappedValue = MarkDraft($0) }
    }
}

struct MarkEditor: View {
    let itemID: String
    let draft: MarkDraft
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failed = false
    @State private var asksErase = false
    @FocusState private var focus: Bool
    // 存過的，或剛打了還沒存的
    private var hasNote: Bool { !(draft.mark?.note ?? "").isEmpty || !text.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(draft.mark?.quote ?? draft.selection?.quote ?? "")
                        .foregroundStyle(palette.ink2)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(Palette.yellow).frame(width: 3) }
                }
                .listRowBackground(palette.field)
                Section {
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden)
                        .foregroundStyle(palette.ink)
                        .focused($focus)
                        .frame(minHeight: 120)
                        .accessibilityLabel("備註")
                } header: {
                    Label("備註", systemImage: "note.text").foregroundStyle(palette.blue)
                } footer: {
                    Text("不填備註就只保留畫線。").foregroundStyle(palette.ink2)
                }
                .listRowBackground(palette.field)
                if draft.mark != nil {
                    Button("擦掉畫線", role: .destructive) { if hasNote { asksErase = true } else { save(erase: true) } }
                        .foregroundStyle(palette.danger)
                        .listRowBackground(palette.field)
                        .alert("連備註一起擦掉？", isPresented: $asksErase) {
                            Button("取消", role: .cancel) {}
                            Button("擦掉畫線和備註", role: .destructive) { save(erase: true) }
                        } message: { Text("擦掉之後救不回來。") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.card)
            .navigationTitle(draft.mark == nil ? "寫備註" : "編輯備註")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("儲存") { save() } }
            }
            .onAppear {
                text = draft.mark?.note ?? ""
                failed = draft.failure
                focus = draft.mark == nil && !failed
            }
            .alert("沒存到\(Device.name)", isPresented: $failed) { Button("知道了") {} }
            message: { Text("請確認\(Device.name)還有空間，再試一次。") }
        }
        .panelTint(palette.ink)
        .preferredColorScheme(palette.id.isDark ? .dark : .light)
        .interactiveDismissDisabled(text != (draft.mark?.note ?? "")) // 打了字就不能一拉就關，免得整段不見
    }

    private func save(erase: Bool = false) {
        do {
            if let mark = draft.mark {
                if erase { try store.deleteMark(mark) }
                else { try store.editMark(mark, note: text) }
            } else if let selection = draft.selection {
                try store.addMark(itemID, selection: selection, note: text)
            }
            dismiss()
        } catch { failed = true }
    }
}

struct MarksList: View {
    let session: ReaderSession
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var draft: MarkDraft?

    var body: some View {
        let marks = store.marks(for: session.item.id)
        List(marks) { mark in
            HStack(alignment: .top, spacing: 8) {
                Button {
                    session.go(mark: mark)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        if mark.unresolved { Text("原文位置待確認").foregroundStyle(palette.ink3).font(.caption) }
                        else if session.chapters.count > 1 {
                            Text("第 \(mark.ch + 1) 章").font(.caption).foregroundStyle(palette.blue)
                        }
                        Text(mark.quote).foregroundStyle(palette.ink).lineLimit(4)
                        if let note = mark.note {
                            Text(note).font(.subheadline).foregroundStyle(palette.blue).lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(Palette.yellow).frame(width: 3) }
                    .contentShape(Rectangle())
                }
                .disabled(mark.unresolved)
                .accessibilityLabel(words(mark))
                .accessibilityHint("跳到畫線的位置")
                Button { draft = MarkDraft(mark) } label: {
                    // 半高的面板會整個縮成約 0.96 倍，46 點畫出來才有 44 點。空白處也要點得到
                    Image(systemName: "square.and.pencil").frame(width: max(46, Device.keySide), height: max(46, Device.keySide)).contentShape(.rect)
                }
                .foregroundStyle(palette.blue)
                .accessibilityLabel("編輯備註")
            }
            .buttonStyle(.plain)
            .listRowBackground(palette.card)
            .listRowSeparatorTint(palette.rule)
        }
        .listStyle(.plain)
        .overlay {
            if marks.isEmpty {
                ContentUnavailableView("還沒有畫線", systemImage: "highlighter",
                    description: Text("長按內文選字，就能畫線或寫備註。"))
            }
        }
        .sheet(item: $draft) { MarkEditor(itemID: session.item.id, draft: $0) }
    }

    // 旁白看不到黃線和藍字，要說出哪段是原文、哪段是備註
    private func words(_ mark: ReaderMark) -> String {
        var out = mark.unresolved ? ["原文位置待確認"] : session.chapters.count > 1 ? ["第 \(mark.ch + 1) 章"] : []
        out.append("畫線：" + mark.quote)
        if let note = mark.note { out.append("備註：" + note) }
        return out.joined(separator: "，")
    }
}

struct ReaderPanel: View {
    enum Tab: String, CaseIterable, Identifiable { case contents = "目錄", marks = "畫線", display = "顯示"; var id: Self { self } }
    let session: ReaderSession
    @State var tab: Tab
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch tab {
                case .contents: contents
                case .marks: MarksList(session: session)
                case .display: DisplaySettings(item: session.item).id(palette.id)
                }
            }
                .scrollContentBackground(.hidden)
                .background(palette.card)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("分頁", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue) } }.pickerStyle(.segmented).frame(width: 224)
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } }
                }
                .toolbarTitleDisplayMode(.inline)
        }
        .panelTint(palette.ink)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(palette.card)
        .preferredColorScheme(palette.id.isDark ? .dark : .light)
    }

    private var contents: some View {
        ScrollViewReader { proxy in
            List(session.chapters, id: \.index) { c in
                row(c.index, c.title.isEmpty ? session.item.title : c.title, anchor: nil)
                ForEach(c.subs, id: \.id) { s in
                    Button { jump(c.index, s.id) } label: { Text(s.title).font(.subheadline).foregroundStyle(palette.ink2).padding(.leading, 34).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading) }
                        .listRowBackground(palette.card)
                }
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(session.chapter, anchor: .center) }
        }
    }

    private func row(_ n: Int, _ title: String, anchor: String?) -> some View {
        Button { jump(n, anchor) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(n + 1)").font(.numeral(17, relativeTo: .body)).foregroundStyle(palette.blue).frame(minWidth: 22, alignment: .trailing)
                Text(title).foregroundStyle(palette.ink).fontWeight(n == session.chapter ? .bold : .regular).frame(maxWidth: .infinity, alignment: .leading)
                if n == session.chapter { Image(systemName: "bookmark.fill").font(.footnote).foregroundStyle(palette.ink3).accessibilityLabel("目前在這章") }
            }
            .frame(minHeight: 30)
        }
        .id(n)
        .accessibilityIdentifier("chapter.\(n)")
        .listRowBackground(palette.card)
        .listRowSeparatorTint(palette.rule)
    }

    private func jump(_ n: Int, _ anchor: String?) {
        session.go(chapter: n, anchor: anchor)
        dismiss()
    }

}
