import SwiftUI
import Testing
@testable import TandemNative

@MainActor struct ThemeTests {
    @Test func statusLabels() {
        #expect(Set(StateMarkKind.allCases.map(\.label)) == ["播放中","暫停","背景暫停","準備中","正在存到手機","已存手機","沒有網路","讀不到","還沒存到手機"])
    }

    @Test func bundledFonts() {
        for weight in ["Bold", "Medium"] {
            #expect(UIFont(name: "BarlowCondensed-" + weight, size: 15) != nil)
        }
    }

    // 網頁版三色條的藍用 --blue，會跟主題走，不是寫死的
    @Test func stripesFollowTheme() {
        for id in ThemeID.allCases {
            #expect(Stripes.base(Palette(id)) == [Palette.red, Palette.yellow, Palette(id).blue], "\(id)")
        }
    }

    // 「正在聽」的章號：藍字放在深色外框上要讀得到
    @Test func chapterNumbersReadable() {
        func light(_ c: Color) -> Double {
            let r = c.resolve(in: EnvironmentValues())
            return 0.2126 * Double(r.linearRed) + 0.7152 * Double(r.linearGreen) + 0.0722 * Double(r.linearBlue)
        }
        for id in ThemeID.allCases {
            let p = Palette(id)
            #expect((light(p.tapeBlue) + 0.05) / (light(p.tape) + 0.05) >= 4.5, "\(id)")
        }
    }

    // 「擦掉畫線」「停止分享」：紅字放在表單格子上（內文卡疊 6% 墨色）
    @Test func dangerReadable() {
        func parts(_ c: Color) -> [Double] { let r = c.resolve(in: EnvironmentValues()); return [r.red, r.green, r.blue].map(Double.init) }
        func light(_ c: [Double]) -> Double {
            let l = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        for id in ThemeID.allCases {
            let p = Palette(id)
            let field = light(zip(parts(p.card), parts(p.ink)).map { $0 * 0.94 + $1 * 0.06 })
            func ratio(_ c: Color) -> Double { let t = light(parts(c)); return (max(t, field) + 0.05) / (min(t, field) + 0.05) }
            let system = UIColor.systemRed.resolvedColor(with: UITraitCollection(userInterfaceStyle: p.id.isDark ? .dark : .light))
            print("紅字對比｜\(id.name)｜系統紅 \(ratio(Color(uiColor: system)))｜現在 \(ratio(p.danger))")
            #expect(ratio(p.danger) >= 4.5, "\(id)")
        }
    }

    // 離開全螢幕的小圖示是半透明的，疊在書頁上算出來，圖示對它的底也要到 3
    @Test func leaveFullIconReadable() {
        func mix(_ top: UInt32, _ under: UInt32) -> [Double] {
            [16, 8, 0].map { ReaderLook.leaveOpacity * Double(top >> $0 & 0xFF) + (1 - ReaderLook.leaveOpacity) * Double(under >> $0 & 0xFF) }
        }
        func light(_ c: [Double]) -> Double {
            let l = c.map { $0 / 255 }.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        for id in ThemeID.allCases {
            let h = Palette(id).hex
            #expect((light(mix(h.tapeInk, h.card)) + 0.05) / (light(mix(h.tape, h.card)) + 0.05) >= 3, "\(id)")
        }
    }

    @Test func webColors() {
        let values: [ThemeID: [UInt32]] = [
            .cassette: [0x2a1c15,0x3a2a21,0x8e705d,0xd8c9bd,0xb3a194,0xffffff,0x1a1a1a,0x4d4d4d,0x6e6e6e,0xe6e0db,0x1d5fa8],
            .kraft: [0x3b2a1e,0x4a3628,0x9d7f6a,0xd8c9bd,0xb3a194,0xf3e9d2,0x2b2118,0x554536,0x6f5d4c,0xdccdae,0x1d5fa8],
            .night: [0x120c09,0x1f1611,0x7a604f,0xd8c9bd,0xb3a194,0x1d1612,0xe9dfd5,0xc4b6a9,0xa39384,0x3a2e26,0x6aa2e6],
            .ink: [0,0x111111,0x606060,0xd8c9bd,0xb3a194,0,0xd6d6d6,0xb0b0b0,0x8f8f8f,0x2a2a2a,0x6aa2e6],
            .navy: [0x0c1624,0x15243a,0x4e6e9f,0xd5deea,0xa3b2c7,0x132235,0xdfe7f0,0xb8c5d6,0x94a4ba,0x26384f,0x7fb2f0]
        ]
        for id in ThemeID.allCases {
            let h = Palette(id).hex
            let actual = [h.tape,h.tape2,h.tapeLine,h.tapeInk,h.tapeDim,h.card,h.ink,h.ink2,h.ink3,h.rule,h.blue]
            #expect(actual == values[id])
        }
        #expect([Palette.red, Palette.redKey, Palette.yellow, Palette.reel] ==
            [0xe4572e, 0xc8461f, 0xf2b705, 0x5a3b2c].map(Color.init(hex:)))
    }
}
