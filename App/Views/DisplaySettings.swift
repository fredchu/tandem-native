import SwiftUI
import TandemKit

struct DisplaySettings: View {
    let item: LibraryItem
    @Environment(\.palette) private var palette

    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var store
    @State private var failed = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            ThemePickers().listRowBackground(palette.field)
            Section {
                Stepper(value: $settings.fontSize, in: 13 ... 30) { LabeledContent("字級") { Text("\(Int(settings.fontSize))").font(.numeral(17, relativeTo: .body)).foregroundStyle(palette.ink2) } }
                    .accessibilityValue("\(Int(settings.fontSize))").accessibilityIdentifier("字級")
                Stepper(value: $settings.lineHeight, in: 1.4 ... 2.4, step: 0.05) { LabeledContent("行距") { Text(settings.lineHeight, format: .number.precision(.fractionLength(2))).font(.numeral(17, relativeTo: .body)).foregroundStyle(palette.ink2) } }
                Picker("字體", selection: $settings.typography.font) {
                    Text("黑體").tag("sans")
                    Text("明體").tag("serif")
                    Text("楷體").tag("kai")
                    Text("照書本").tag("book")
                }
                Picker("對齊", selection: $settings.typography.align) {
                    Text("照書本").tag("book")
                    Text("靠左").tag("start")
                    Text("左右對齊").tag("justify")
                }
            } header: { Text("文字").foregroundStyle(palette.ink2) }
            .listRowBackground(palette.field)
            Section {
                Picker("閱讀方式", selection: $settings.typography.layout) {
                    Text("捲動").tag("scroll")
                    Text("單欄翻頁").tag("pages")
                    #if os(visionOS)
                    Text("雙欄翻頁").tag("columns") // 視窗太窄時自動變單欄
                    #endif
                }
                .disabled(item.imageBook || settings.typography.vertical == "on")
                Picker("書寫方向", selection: $settings.typography.vertical) {
                    Text("照書本").tag("book")
                    Text("橫排").tag("off")
                    Text("直排").tag("on")
                }
                if item.bilingual {
                    Picker("對照顯示", selection: $settings.typography.bilingual) {
                        Text("對照").tag("both")
                        Text("中文").tag("zh")
                        Text("外文").tag("en")
                    }
                }
                Toggle("簡轉繁", isOn: Binding(get: { store.s2t(for: item.id) }, set: {
                    do { try store.setS2T($0, for: item.id) }
                    catch { failed = true }
                }))
            } header: { Text("版面").foregroundStyle(palette.ink2) }
            .listRowBackground(palette.field)
        }
        .foregroundStyle(palette.ink)
        .alert("設定沒存到\(Device.name)", isPresented: $failed) { Button("知道了") {} }
    }
}

// 設定與閱讀畫面共用
struct ThemePickers: View {
    @Environment(AppSettings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
        Section("主題") {
            Picker("外觀", selection: $settings.theme) {
                Text("跟系統").tag(ThemeChoice.system)
                ForEach(ThemeID.allCases) { Text($0.name).tag(ThemeChoice.fixed($0)) }
            }
            if settings.theme == .system {
                Picker("白天用", selection: $settings.light) { ForEach(ThemeID.allCases.filter { !$0.isDark }) { Text($0.name) } }
                Picker("晚上用", selection: $settings.dark) { ForEach(ThemeID.allCases.filter(\.isDark)) { Text($0.name) } }
            }
        }
    }
}
