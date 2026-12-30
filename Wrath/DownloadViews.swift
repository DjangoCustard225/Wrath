import SwiftUI
import WrathCore

struct DownloadsView: View {
    let store: DownloadStore
    let add: () -> Void
    let showProgress: (UUID) -> Void
    let signIn: (JobItem) -> Void
    @State private var confirmingClear = false
    /// The last download is over, but the work after it is taking long enough to mention.
    @State private var showsFinishing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isFinishing: Bool { store.isDownloadOccupied && store.activeItem == nil }
    private var showsList: Bool { store.addsToUpNext || !store.failed.isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if showsList {
                    // A list, so rows can be swiped away.
                    List {
                        rows
                            .listRowInsets(EdgeInsets(top: 6, leading: Look.margin, bottom: 6, trailing: Look.margin))
                            .listRowSeparator(.hidden).listRowBackground(Color.clear)
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                    .readableColumn()
                    .contentMargins(.top, 6, for: .scrollContent).contentMargins(.bottom, 18, for: .scrollContent)
                    .animation(reduceMotion ? nil : .smooth, value: store.upNext.map(\.id) + store.failed.map(\.id))
                    .wrathSoftScrollEdges()
                } else {
                    LiquidPlusButton(diameter: 104, action: add)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Wrath")
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                if showsList {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add a link", systemImage: "plus", action: add)
                            .accessibilityHint(
                                store.addsToUpNext ? "Adds a link to Up Next" : "Choose a link to download")
                    }
                }
            }
        }
        // Usually it is only an instant, and the list would jump for nothing.
        .task(id: isFinishing) {
            showsFinishing = false
            guard isFinishing, (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            showsFinishing = true
        }
    }

    @ViewBuilder private var rows: some View {
        if let item = store.activeItem {
            Button {
                showProgress(item.id)
            } label: {
                ActiveDownloadRow(item: item)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("open-download-progress")
            .accessibilityHint("Show download details and controls")
        } else if showsFinishing {
            ProgressView(store.isCancelling ? "Cancelling…" : "Finishing up…").frame(maxWidth: .infinity).padding(
                .vertical, 24)
        }
        // Links waiting for the current download. Each starts on its own when the one before it finishes.
        if !store.upNext.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                header(store.upNext.count == 1 ? "Up Next" : "Up Next · \(store.upNext.count)")
                Spacer()
                if store.upNext.count > 1 {
                    Button("Clear") { confirmingClear = true }
                        .font(.subheadline).buttonStyle(.borderless).accessibilityLabel("Clear Up Next")
                        .confirmationDialog(
                            "Remove all \(store.upNext.count) links from Up Next?", isPresented: $confirmingClear,
                            titleVisibility: .visible
                        ) {
                            Button("Remove all", role: .destructive) { store.removeFromUpNext(store.upNext) }
                        }
                }
            }
            ForEach(store.upNext) { item in
                UpNextRow(item: item, remove: { store.removeFromUpNext(item) }) {
                    store.removeFromUpNext(store.waitingWith(item))
                }
            }
        }
        if !store.failed.isEmpty {
            header("Failed")
            ForEach(store.failed) { item in
                FailedRow(
                    item: item, signIn: { signIn(item) }, retry: { store.retry(item) },
                    remove: { store.removeFailed(item) }
                )
                .disabled(item === store.running)
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.headline).padding(.horizontal, 2).padding(.top, 12).accessibilityAddTraits(.isHeader)
    }
}

// The actions only reach the screen that holds the tabs, so they stay the same. Without this, opening a sheet or
// switching tabs would draw every tab again.
extension DownloadsView: @MainActor Equatable {
    static func == (first: Self, second: Self) -> Bool { first.store === second.store }
}

/// A link waiting its turn. Swiping it left removes it.
private struct UpNextRow: View {
    let item: JobItem
    let remove: () -> Void
    let removePlaylist: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            DownloadThumbnail(item: item)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.downloadTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.downloadFormat).font(.caption).foregroundStyle(.secondary)
                PlaylistPlaceLabel(place: item.job.playlist)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(MediaCardStyle())
        .accessibilityElement(children: .combine)
        .swipeToRemove(remove)
        .contextMenu {
            CopyLinkButton(link: item.job.sourceURL)
            Button("Remove from Up Next", systemImage: "trash", role: .destructive, action: remove)
            if item.job.playlist != nil {
                Button(
                    "Remove whole playlist", systemImage: "text.badge.xmark", role: .destructive, action: removePlaylist
                )
            }
        }
    }
}

private struct CopyLinkButton: View {
    let link: URL
    var body: some View {
        Button("Copy link", systemImage: "doc.on.doc") { UIPasteboard.general.url = link }
    }
}

/// "3 of 12 · Playlist name" under a playlist's video.
struct PlaylistPlaceLabel: View {
    let place: PlaylistPlace?
    var body: some View {
        if let place { Text(place.label).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
    }
}

/// A download that stopped early, with why and a way to continue it. Swiping it left removes it.
private struct FailedRow: View {
    let item: JobItem
    let signIn: () -> Void
    let retry: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                DownloadThumbnail(item: item)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.downloadTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.downloadFormat).font(.caption).foregroundStyle(.secondary)
                    PlaylistPlaceLabel(place: item.job.playlist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            if let error = item.job.error {
                // Not a Label: lists space its icon for a settings row.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text(error).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(spacing: 10) { actions }
            }
            .wrathGlassButton().wrathButtonShape().controlSize(.regular)
        }
        .modifier(MediaCardStyle())
        .swipeToRemove(remove)
        .contextMenu {
            Button("Retry", systemImage: "arrow.clockwise", action: retry)
            CopyLinkButton(link: item.job.sourceURL)
            Button("Remove", systemImage: "trash", role: .destructive, action: remove)
        }
    }

    @ViewBuilder private var actions: some View {
        if item.signInSite != nil {
            Button(action: signIn) {
                CapsuleButtonTitle(title: "Sign in", systemImage: "person.crop.circle")
            }
            .accessibilityIdentifier("sign-in-for-download")
        }
        Button(action: retry) {
            CapsuleButtonTitle(title: "Retry", systemImage: "arrow.clockwise")
        }
        .accessibilityIdentifier("retry-download")
    }
}

extension View {
    /// The button isn't marked destructive. SwiftUI would take the row away before the download is gone, and the app
    /// would crash when the row's heading goes with it.
    fileprivate func swipeToRemove(_ remove: @escaping () -> Void) -> some View {
        swipeActions(edge: .trailing) {
            Button("Remove", systemImage: "trash", action: remove).tint(.red)
        }
    }
}

private struct DownloadThumbnail: View {
    let item: JobItem
    var body: some View {
        MediaArtwork(
            url: item.downloadArtwork, kind: item.job.kind, maxPixelSize: 320, wholeCornerRadius: Look.thumbnail
        )
        // The next download never starts with this one's picture.
        .id(item.id)
        .frame(width: 96, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: Look.thumbnail))
    }
}

private struct LiquidPlusButton: View {
    let diameter: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: diameter * 0.4, weight: .light))
                .foregroundStyle(.orange)
                .frame(width: diameter, height: diameter)
        }
        .wrathGlassButton()
        .buttonBorderShape(.circle)
        .accessibilityLabel("Add a link")
        .accessibilityHint("Choose a link to download video, audio, or photos")
    }
}

private struct ActiveDownloadRow: View {
    let item: JobItem
    var body: some View {
        HStack(spacing: 12) {
            DownloadThumbnail(item: item)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.downloadTitle).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                // The parts that change several times a second, apart from the rest.
                ActiveDownloadStatus(item: item)
                PlaylistPlaceLabel(place: item.job.playlist)
                ActiveDownloadBar(item: item)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.primary).modifier(MediaCardStyle())
        .accessibilityElement(children: .combine)
    }
}

private struct ActiveDownloadBar: View {
    let item: JobItem
    var body: some View {
        // As high whichever it shows, so the row keeps its size from start to finish.
        ZStack(alignment: .leading) {
            if item.progressKnown {
                ProgressView(value: item.clampedProgress).tint(.orange)
            } else if !item.isPaused {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(height: 14)
    }
}

private struct ActiveDownloadStatus: View {
    let item: JobItem
    var body: some View { Text(status).font(.caption).monospacedDigit().foregroundStyle(.secondary) }

    private var status: String {
        if item.isPaused { return "Paused" }
        switch item.job.state {
        case .resolving: return item.preparationLabel
        case .downloading:
            return item.progressKnown ? "Downloading · \(item.clampedProgress.formatted(.progress))" : "Downloading"
        default: return item.phase.label
        }
    }
}

struct DownloadProgressSheet: View {
    let item: JobItem
    let cancel: () -> Void
    let togglePause: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                DownloadProgressView(item: item, cancel: cancel, togglePause: togglePause)
                    .frame(maxWidth: 600).frame(maxWidth: .infinity)
                    .padding(.horizontal, Look.margin).padding(.top, 12).padding(.bottom, 24)
            }
            .wrathSoftScrollEdges()
            .scrollIndicators(.hidden)
            .navigationTitle("Download").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("dismiss-download-progress")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor: .systemGroupedBackground)).matchesTabs()
        .accessibilityIdentifier("download-progress-sheet")
    }
}
