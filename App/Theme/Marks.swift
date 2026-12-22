import SwiftUI
import TandemKit

// 每本書的色條順序照指紋輪轉，跟網頁版 catno.ts 同一條規則
enum CatNo {
    static func text(_ no: Int?) -> String { no.map { "TND-" + String(format: "%03d", $0) } ?? "TND-···" }
    static func turn(_ id: String) -> Int {
        let part = id.dropFirst(6).prefix(2)
        return (Int(part, radix: 16) ?? 0) % 3
    }
}

struct Stripes: View {
    let id: String
    @Environment(\.palette) private var palette

    static func base(_ palette: Palette) -> [Color] { [Palette.red, Palette.yellow, palette.blue] }
    private var colors: [Color] {
        let base = Self.base(palette), t = CatNo.turn(id)
        return (0 ..< 3).map { base[($0 + t) % 3] }
    }

    var body: some View {
        HStack(spacing: 0) { ForEach(colors, id: \.self) { Rectangle().fill($0) } }
            .accessibilityHidden(true)
    }
}

// 狀態記號：形狀先於顏色，都用目前的前景色
enum StateMarkKind: CaseIterable {
    case playing, paused, backgroundPaused, preparing, saving, saved, noNetwork, error, idle
    var label: String {
        switch self {
        case .playing: "播放中"
        case .paused: "暫停"
        case .backgroundPaused: "背景暫停"
        case .preparing: "準備中"
        case .saving: "正在存到\(Device.name)"
        case .saved: "已存\(Device.name)"
        case .noNetwork: "沒有網路"
        case .error: "讀不到"
        case .idle: "還沒存到\(Device.name)"
        }
    }
}

struct StateMark: View {
    let kind: StateMarkKind
    @ScaledMetric(relativeTo: .footnote) private var side = 10.0
    @ScaledMetric(relativeTo: .footnote) private var reel = 14.0

    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            let line = StrokeStyle(lineWidth: 1.5)
            switch kind {
            case .playing:
                // 兩個捲盤，各挖三個洞才看得出是捲盤，不然只是兩個點
                let w = size.height
                for x in [0, size.width - w] {
                    var p = Path(ellipseIn: CGRect(x: x, y: 0, width: w, height: w))
                    for k in 0 ..< 3 {
                        let a = Double(k) * 2 * .pi / 3 - .pi / 2, hole = w * 0.24
                        p.addEllipse(in: CGRect(x: x + w / 2 + cos(a) * w * 0.24 - hole / 2, y: w / 2 + sin(a) * w * 0.24 - hole / 2, width: hole, height: hole))
                    }
                    ctx.fill(p, with: .foreground, style: FillStyle(eoFill: true))
                }
            case .paused:
                ctx.stroke(Path(ellipseIn: r), with: .foreground, style: line)
                ctx.fill(Path(ellipseIn: r.insetBy(dx: r.width * 0.3, dy: r.height * 0.3)), with: .foreground)
            case .backgroundPaused:
                ctx.stroke(Path(ellipseIn: r), with: .foreground, style: line)
                ctx.clip(to: Path(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height)))
                ctx.fill(Path(ellipseIn: r), with: .foreground)
            case .preparing, .saving:
                ctx.stroke(Path(ellipseIn: r), with: .foreground, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.6]))
            case .saved:
                ctx.stroke(Path(r), with: .foreground, style: line)
            case .noNetwork:
                ctx.stroke(Path(r), with: .foreground, style: line)
                var slash = Path()
                slash.move(to: CGPoint(x: r.minX, y: r.maxY))
                slash.addLine(to: CGPoint(x: r.maxX, y: r.minY))
                ctx.stroke(slash, with: .foreground, style: line)
            case .error:
                var d = Path()
                d.addLines([CGPoint(x: size.width / 2, y: 0), CGPoint(x: size.width, y: size.height / 2),
                            CGPoint(x: size.width / 2, y: size.height), CGPoint(x: 0, y: size.height / 2)])
                d.closeSubpath()
                ctx.fill(d, with: .foreground)
            case .idle:
                ctx.stroke(Path(ellipseIn: r), with: .foreground, style: line)
            }
        }
        .frame(width: kind == .playing ? reel * 2.15 : side, height: kind == .playing ? reel : side)
        .accessibilityLabel(kind.label)
    }
}

// 捲盤：捲帶越厚代表那一側越多
struct Reel: View {
    let fill: Double // 0...1
    var size: CGFloat = 44

    var body: some View {
        let d = size * (0.58 + 0.42 * min(max(fill, 0), 1))
        ZStack {
            Circle().fill(Palette.reel)
            Circle().strokeBorder(.white, lineWidth: max(1.5, size * 0.06))
            Hub().stroke(.white, lineWidth: max(1.5, size * 0.05)).frame(width: size * 0.3, height: size * 0.3)
        }
        .frame(width: d, height: d)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private nonisolated struct Hub: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path(ellipseIn: r)
            let c = CGPoint(x: r.midX, y: r.midY)
            for k in 0 ..< 3 {
                let a = Double(k) * 2 * .pi / 3 - .pi / 2
                p.move(to: CGPoint(x: c.x + cos(a) * r.width * 0.16, y: c.y + sin(a) * r.width * 0.16))
                p.addLine(to: CGPoint(x: c.x + cos(a) * r.width * 0.5, y: c.y + sin(a) * r.width * 0.5))
            }
            return p
        }
    }
}
