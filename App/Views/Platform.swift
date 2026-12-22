import SwiftUI

// iPhone 與 Vision Pro 的差別集中在這裡。iPhone 用系統玻璃；visionOS 沒有這組玻璃，改用實心底加注視效果
enum Column {
    // 清單比視窗邊再縮進多少。眼鏡的視窗很寬，內容最寬 820 點置中；wide：封面牆用滿視窗。
    // 列自己還有 16 點邊界，所以先扣掉。iPhone 不縮
    static func side(_ width: Double, wide: Bool = false) -> Double {
        #if os(visionOS)
        wide ? 8 : max(8, (width - 820) / 2 - 16)
        #else
        0
        #endif
    }
}

#if os(visionOS)
private struct Columned: ViewModifier {
    let list: Bool
    @State private var width = 0.0
    func body(content: Content) -> some View {
        Group {
            if list { content.contentMargins(.horizontal, Column.side(width), for: .scrollContent) }
            else { content.padding(.horizontal, Column.side(width)).frame(maxWidth: .infinity) }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
}
#endif

enum TapeTitleRow {
    #if os(visionOS)
    static let isRow = true
    #else
    static let isRow = false
    #endif
}

// 一段清單。visionOS 會給黏在頂端的段標題墊一塊灰底，所以改成一般的列，跟著捲走
struct TapeSection<Title: View, Rows: View>: View {
    @ViewBuilder let rows: Rows
    @ViewBuilder let title: Title
    @Environment(\.palette) private var palette
    var body: some View {
        #if os(visionOS)
        Section {
            title.accessibilityAddTraits(.isHeader)
                .listRowBackground(palette.tape).listRowSeparator(.hidden).listRowHoverEffectDisabled()
            rows
        }
        #else
        Section { rows } header: { title }
        #endif
    }
}

extension Palette {
    // 蓋在內文上的面板用什麼色。visionOS 系統元件的字一律是白的，放淺色面板上看不見，所以淺色主題也用深色面板
    var panel: Palette {
        #if os(visionOS)
        id.isDark ? self : Palette(.night)
        #else
        self
        #endif
    }
}

extension View {
    @ViewBuilder func softKey() -> some View {
        #if os(visionOS)
        buttonStyle(.bordered).buttonBorderShape(.capsule).tint(nil) // 帶著強調色的話，整顆會塗成跟圖示同色
        #else
        buttonStyle(.glass)
        #endif
    }

    @ViewBuilder func strongKey() -> some View {
        #if os(visionOS)
        buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        #else
        buttonStyle(.glassProminent)
        #endif
    }

    // 浮在內容上的一塊。touch：iPhone 按下時玻璃會跟著動
    @ViewBuilder func floating(_ tint: Color? = nil, touch: Bool = false, in shape: some Shape) -> some View {
        #if os(visionOS)
        background(Color.white.opacity(0.12), in: shape).background(tint ?? .clear, in: shape) // 底色跟外框一樣深，再加一層淡白才看得出是一塊
        #else
        glassEffect(.regular.tint(tint).interactive(touch), in: shape)
        #endif
    }

    // 眼鏡的標題後面是空的，清單捲上去會跟字疊在一起。用外框底色蓋實，一路蓋到視窗頂
    @ViewBuilder func coversTop(_ color: Color) -> some View {
        #if os(visionOS)
        background(color, ignoresSafeAreaEdges: .top)
        #else
        self
        #endif
    }

    // 清單（list）或清單上面的一行字，跟標題對齊同一條線
    @ViewBuilder func columned(list: Bool = true) -> some View {
        #if os(visionOS)
        modifier(Columned(list: list))
        #else
        self
        #endif
    }

    // 眼鏡會把強調色塗滿整顆鍵，字和圖示就看不見；所以面板與選單鍵不帶強調色
    @ViewBuilder func quietMenu() -> some View {
        #if os(visionOS)
        tint(nil)
        #else
        self
        #endif
    }
    @ViewBuilder func panelTint(_ color: Color) -> some View {
        #if os(visionOS)
        tint(nil)
        #else
        tint(color)
        #endif
    }
    // 眼鏡的說明頁不會自己撐滿，疊在上面的標題列會跟著掉到中間
    @ViewBuilder func fillsHeight() -> some View {
        #if os(visionOS)
        frame(maxHeight: .infinity)
        #else
        self
        #endif
    }

    // 段標題在眼鏡上也是一列，不要被系統的最低列高撐開
    @ViewBuilder func lowRows() -> some View {
        #if os(visionOS)
        environment(\.defaultMinListRowHeight, 0)
        #else
        self
        #endif
    }

    // 標題底下的小字（書櫃是什麼時候的）。visionOS 一律用自己畫的標題，小字接在標題右邊
    @ViewBuilder func smallTitle(_ words: String) -> some View {
        #if os(visionOS)
        self
        #else
        navigationSubtitle(words)
        #endif
    }
}
