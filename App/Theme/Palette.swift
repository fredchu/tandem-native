import SwiftUI

// 色值照 tandem-reader 的 src/app.css。三色分工固定：紅＝正在唸與播放鍵、黃＝畫線、藍＝備註與章號。
enum ThemeID: String, CaseIterable, Identifiable, Codable {
    case cassette, kraft, night, ink, navy
    var id: Self { self }
    var name: String {
        switch self {
        case .cassette: "卡帶"
        case .kraft: "牛皮紙"
        case .night: "夜間"
        case .ink: "墨黑"
        case .navy: "藍帶"
        }
    }
    var isDark: Bool { self == .night || self == .ink || self == .navy }
}

struct Palette: Equatable {
    struct Hex: Equatable {
        var tape: UInt32 = 0x2A1C15, tape2: UInt32 = 0x3A2A21, tapeLine: UInt32 = 0x8E705D
        var tapeInk: UInt32 = 0xD8C9BD, tapeDim: UInt32 = 0xB3A194
        var card: UInt32 = 0xFFFFFF, ink: UInt32 = 0x1A1A1A, ink2: UInt32 = 0x4D4D4D, ink3: UInt32 = 0x6E6E6E
        var rule: UInt32 = 0xE6E0DB, blue: UInt32 = 0x1D5FA8
    }

    let id: ThemeID
    let hex: Hex

    init(_ id: ThemeID) {
        self.id = id
        hex = switch id {
        case .cassette: Hex()
        case .kraft: Hex(tape: 0x3B2A1E, tape2: 0x4A3628, tapeLine: 0x9D7F6A, card: 0xF3E9D2,
                         ink: 0x2B2118, ink2: 0x554536, ink3: 0x6F5D4C, rule: 0xDCCDAE)
        case .night: Hex(tape: 0x120C09, tape2: 0x1F1611, tapeLine: 0x7A604F, card: 0x1D1612,
                         ink: 0xE9DFD5, ink2: 0xC4B6A9, ink3: 0xA39384, rule: 0x3A2E26, blue: 0x6AA2E6)
        case .ink: Hex(tape: 0x000000, tape2: 0x111111, tapeLine: 0x606060, card: 0x000000,
                       ink: 0xD6D6D6, ink2: 0xB0B0B0, ink3: 0x8F8F8F, rule: 0x2A2A2A, blue: 0x6AA2E6)
        case .navy: Hex(tape: 0x0C1624, tape2: 0x15243A, tapeLine: 0x4E6E9F, tapeInk: 0xD5DEEA, tapeDim: 0xA3B2C7,
                        card: 0x132235, ink: 0xDFE7F0, ink2: 0xB8C5D6, ink3: 0x94A4BA, rule: 0x26384F, blue: 0x7FB2F0)
        }
    }

    var tape: Color { Color(hex: hex.tape) }
    var tape2: Color { Color(hex: hex.tape2) }
    var tapeLine: Color { Color(hex: hex.tapeLine) }
    var tapeInk: Color { Color(hex: hex.tapeInk) }
    var tapeDim: Color { Color(hex: hex.tapeDim) }
    var card: Color { Color(hex: hex.card) }
    var ink: Color { Color(hex: hex.ink) }
    var ink2: Color { Color(hex: hex.ink2) }
    var ink3: Color { Color(hex: hex.ink3) }
    var rule: Color { Color(hex: hex.rule) }
    var blue: Color { Color(hex: hex.blue) }
    var field: some View { card.overlay(ink.opacity(0.06)) } // 內文卡上的表單格子
    var tapeBlue: Color { Color(hex: id.isDark ? hex.blue : 0x6AA2E6) } // 外框一律深色，淺色主題的藍放上去太暗

    static let red = Color(hex: 0xE4572E)
    static let redKey = Color(hex: 0xC8461F) // 壓白字的紅，對比才到 4.5
    static let yellow = Color(hex: 0xF2B705)
    static let reel = Color(hex: 0x5A3B2C)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    @Entry var palette = Palette(.cassette)
}

extension Font {
    // 窄體只印號碼：書號、時間、百分比
    static func numeral(_ size: CGFloat, relativeTo style: Font.TextStyle = .subheadline, bold: Bool = true) -> Font {
        .custom(bold ? "BarlowCondensed-Bold" : "BarlowCondensed-Medium", size: size, relativeTo: style).monospacedDigit()
    }
}

extension View {
    // 外框畫面的底。外框一律深色，系統元件也用深色外觀
    func tapeBackground() -> some View { modifier(TapeBackground()) }
}

private struct TapeBackground: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(palette.tape.ignoresSafeArea())
    }
}
