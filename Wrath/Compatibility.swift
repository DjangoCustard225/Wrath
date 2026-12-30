import SwiftUI

// Shared controls keep both build variants on the same view and data paths.
extension View {
    /// - Parameter overMedia: Whether the button, a round one, lies over a photo or video of any brightness.
    @ViewBuilder func wrathGlassButton(clear: Bool = false, overMedia: Bool = false) -> some View {
        #if WRATH_COMPATIBILITY
            // Gray, like other secondary buttons. The app's orange would turn brown on black.
            if overMedia {
                self.buttonStyle(.bordered).tint(.gray).foregroundStyle(.primary)
                    .background(.thinMaterial, in: .circle)
            } else {
                self.buttonStyle(.bordered).tint(.gray).foregroundStyle(.primary)
            }
        #else
            if #available(iOS 26, *) {
                if clear { self.buttonStyle(.glass(.clear)) } else { self.buttonStyle(.glass) }
            } else {
                self.buttonStyle(.bordered)
            }
        #endif
    }

    @ViewBuilder func wrathBottomBar<Bar: View>(@ViewBuilder content: () -> Bar) -> some View {
        #if WRATH_COMPATIBILITY
            self.modifier(BottomBar(bar: content()))
        #else
            if #available(iOS 26, *) {
                self.safeAreaBar(edge: .bottom, spacing: 0, content: content)
            } else {
                self.safeAreaInset(edge: .bottom, spacing: 0) { content().background(.bar) }
            }
        #endif
    }

    /// For the content of a scrolling page inside `wrathBottomBar`.
    @ViewBuilder func wrathScrollsUnderBottomBar() -> some View {
        #if WRATH_COMPATIBILITY
            self.modifier(BottomBarReach())
        #else
            self
        #endif
    }

    /// The shape of a large button.
    @ViewBuilder func wrathButtonShape() -> some View {
        #if WRATH_COMPATIBILITY
            self.buttonBorderShape(.automatic)
        #else
            self.buttonBorderShape(.capsule)
        #endif
    }

    /// The color of a Cancel button in a navigation bar: white on glass, and the app's own before that.
    @ViewBuilder func wrathCancelTint() -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            self.tint(.primary)
        #endif
    }

    @ViewBuilder func wrathSoftScrollEdges() -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            if #available(iOS 26, *) { self.scrollEdgeEffectStyle(.soft, for: .all) } else { self }
        #endif
    }

    @ViewBuilder func wrathHideBottomEdge(_ hidden: Bool) -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            if #available(iOS 26, *) { self.scrollEdgeEffectHidden(hidden, for: .bottom) } else { self }
        #endif
    }

    @ViewBuilder func wrathMinimizeTabs(_ minimizes: Bool) -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            if #available(iOS 26, *) { self.tabBarMinimizeBehavior(minimizes ? .onScrollDown : .never) } else { self }
        #endif
    }

    @ViewBuilder func wrathLibraryToolbar(atTop: Bool) -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            if #available(iOS 27, *) {
                self.toolbarMinimizationBehavior(atTop ? .never : .onScrollDown, for: .navigationBar)
                    .toolbarMinimizationRestoration(.atScrollEdge, for: .navigationBar)
                    .toolbarMinimizationSafeAreaAdjustment(.disabled, for: .navigationBar)
            } else {
                self
            }
        #endif
    }
}

#if WRATH_COMPATIBILITY
    extension EnvironmentValues {
        @Entry fileprivate var contentUnderBottomBar = Binding.constant(false)
    }

    /// Buttons at the bottom of a page, on the background iOS gives its own bars there: a blur with a line above it, while
    /// there is content underneath.
    private struct BottomBar<Bar: View>: ViewModifier {
        let bar: Bar
        @State private var hasContentUnderneath = false

        func body(content: Content) -> some View {
            content
                .environment(\.contentUnderBottomBar, $hasContentUnderneath)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bar.background {
                        Rectangle().fill(.bar).overlay(alignment: .top) { Divider() }
                            .ignoresSafeArea(edges: .bottom)
                            .opacity(hasContentUnderneath ? 1 : 0)
                            .animation(.easeInOut(duration: 0.15), value: hasContentUnderneath)
                    }
                }
        }
    }

    private struct BottomBarReach: ViewModifier {
        @Environment(\.contentUnderBottomBar) private var isUnderBar

        func body(content: Content) -> some View {
            content.onGeometryChange(for: Bool.self) { page in
                guard let visible = page.bounds(of: .scrollView) else { return false }
                return page.size.height > visible.maxY + 1
            } action: {
                isUnderBar.wrappedValue = $0
            }
        }
    }
#endif
