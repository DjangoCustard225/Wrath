import SwiftUI

// Adapted from Quby's CardComponents and TorrentDetail layout.
// Copyright (c) 2026 Ammar Haseeb. MIT license: Resources/Licenses/Quby.txt.
struct DetailCardSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Look.headerSpacing) {
            Text(title).sectionTitle()
            content
        }
    }
}

struct DetailMetricCard: View {
    let title: String
    let value: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .modifier(MediaCardStyle(padding: 16, cornerRadius: Look.detailCard))
        .accessibilityElement(children: .combine)
    }
}

struct DetailValueRow: View {
    let title: String
    let value: String
    var copyable = false
    // Before iOS 26, lists showed the values in gray rather than their names.
    #if WRATH_COMPATIBILITY
        private static let titleColor = Color.primary
        private static let valueColor = Color.secondary
    #else
        private static let titleColor = Color.secondary
        private static let valueColor = Color.primary
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).foregroundStyle(Self.titleColor)
                    valueText
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    Text(title).foregroundStyle(Self.titleColor).fixedSize()
                    Spacer(minLength: 12)
                    valueText.multilineTextAlignment(.trailing)
                }
            }
        }
        .font(Look.rowFont).padding(.vertical, Look.rowPadding)
        .contextMenu {
            if copyable {
                Button("Copy \(title.lowercased())", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = value
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var valueText: some View {
        Text(value).foregroundStyle(Self.valueColor).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
