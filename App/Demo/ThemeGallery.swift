#if DEBUG
import SwiftUI

struct ThemeGallery: View {
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var width = 140.0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(palette.id.name).font(.largeTitle.bold())
                ResumeCard(item: DemoLibrary.items()[1], chapter: DemoLibrary.items()[1].chapterLine)
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                layout {
                    Reel(fill: 0.37)
                    Text("1:50:01").font(.numeral(17))
                    Rectangle().fill(palette.tapeLine).frame(height: 2)
                    Text("3:29:15").font(.numeral(17))
                    Reel(fill: 0.63)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: width), alignment: .leading)], spacing: 16) {
                    ForEach(StateMarkKind.allCases, id: \.self) { kind in
                        HStack { StateMark(kind: kind).accessibilityHidden(true); Text(kind.label) }
                    }
                }
            }.padding()
        }.foregroundStyle(palette.tapeInk).tapeBackground()
    }
}
#endif
