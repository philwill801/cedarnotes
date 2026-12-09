import SwiftUI

private struct CappedHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Content that takes its natural height, but never more than `maxHeight`; beyond that it
/// scrolls. Keeps the sidebar chrome from growing taller than the window (the layout bug
/// where the call list got pushed under the title bar and the window could not be used).
struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var natural: CGFloat = 0
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { g in Color.clear.preference(key: CappedHeightKey.self, value: g.size.height) })
        }
        .onPreferenceChange(CappedHeightKey.self) { natural = $0 }
        .frame(height: natural > 0 ? min(natural, max(maxHeight, 40)) : max(maxHeight, 40))
    }

    /// The height the block will occupy for a given natural height and available window height.
    static func height(natural: CGFloat, window: CGFloat, share: CGFloat) -> CGFloat { min(natural, max(window * share, 40)) }
}

enum SidebarLayoutTests {
    static func tests() -> [(String, Bool)] {
        let small = CappedScroll<EmptyView>.height(natural: 300, window: 480, share: 0.3)
        let roomy = CappedScroll<EmptyView>.height(natural: 100, window: 900, share: 0.3)
        // Worst case at the minimum window: header + search + two capped blocks must leave room for the list.
        let chrome: CGFloat = 52 + 38 + CappedScroll<EmptyView>.height(natural: 125, window: 452, share: 0.3) + CappedScroll<EmptyView>.height(natural: 200, window: 452, share: 0.2) + 4
        return [
            ("Sidebar: a tall block is capped to its share of the window", abs(small - 144) < 0.01),
            ("Sidebar: a short block keeps its natural height", roomy == 100),
            ("Sidebar: at the minimum window the chrome leaves at least 120pt for the call list", 452 - chrome >= 120),
        ]
    }
}
