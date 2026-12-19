import Testing
@testable import TandemNative

struct IndicatorStretchTests {
    private func cuts(_ words: [Double], _ d: Double) -> [Double] {
        var x = 4.0
        return words.map { let w = max($0 + 28, 44) + d; defer { x += w + 2 }; return x + w / 2 + $0 / 4 }
    }
    @Test func fitsMeansNoStretch() {
        #expect(Indicator.stretch(words: [30, 30], room: 300) == 0)
    }
    // 不管可用寬度是多少，邊緣都切在某一組的字上，而且中心露在外面
    @Test func edgeAlwaysCutsALabel() {
        let words = [30.0, 30, 30, 62, 30, 100, 30, 30]
        for room in stride(from: 200.0, through: 420, by: 1) {
            let d = Indicator.stretch(words: words, room: room)
            #expect(d >= 0)
            #expect(cuts(words, d).contains { abs($0 - room) < 0.01 })
        }
    }
}
