import SwiftUI

// iPhone 與 Vision Pro 的差別集中在這裡。iPhone 用系統玻璃；visionOS 沒有這組玻璃，改用實心底加注視效果
extension View {
    @ViewBuilder func softKey() -> some View {
        #if os(visionOS)
        buttonStyle(.bordered).buttonBorderShape(.capsule)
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
        background(tint ?? Color.white.opacity(0.12), in: shape)
        #else
        glassEffect(.regular.tint(tint).interactive(touch), in: shape)
        #endif
    }

    // 標題底下的小字（書櫃是什麼時候的）。visionOS 的導覽列沒有這個位置，放在內容最上面
    @ViewBuilder func smallTitle(_ words: String) -> some View {
        #if os(visionOS)
        safeAreaInset(edge: .top, spacing: 0) {
            if !words.isEmpty { Text(words).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24) }
        }
        #else
        navigationSubtitle(words)
        #endif
    }
}
