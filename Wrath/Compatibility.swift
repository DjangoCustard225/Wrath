import SwiftUI

// Shared controls keep both build variants on the same view and data paths.
extension View {
    /// - Parameter overMedia: Whether the button, a round one, lies over a photo or video of any brightness.
    @ViewBuilder func wrathGlassButton(clear: Bool = false, overMedia: Bool = false) -> some View {
        #if WRATH_COMPATIBILITY
            // Gray, as glass looks on black. The app's orange would turn brown.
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
            self.safeAreaInset(edge: .bottom, spacing: 0) { content().background { BottomFade() } }
        #else
            if #available(iOS 26, *) {
                self.safeAreaBar(edge: .bottom, spacing: 0, content: content)
            } else {
                self.safeAreaInset(edge: .bottom, spacing: 0) { content().background { BottomFade() } }
            }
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

/// Lets a page's content fade out behind the buttons at its bottom, as it does by itself from iOS 26.
private struct BottomFade: View {
    private let color = Color(uiColor: .systemGroupedBackground)

    var body: some View {
        LinearGradient(colors: [color.opacity(0), color], startPoint: .top, endPoint: .bottom).frame(height: 28)
            .frame(maxHeight: .infinity, alignment: .top)
            .background { color.padding(.top, 28).ignoresSafeArea(edges: .bottom) }
            .padding(.top, -28)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
