import SwiftUI
import WrathCore

// Layout adapted from Quby’s AddTorrentView.
// Copyright (c) 2026 Ammar Haseeb. MIT license: Resources/Licenses/Quby.txt.
/// Takes a link, checks what it offers, then collects download options on a second page. A link that
/// arrives complete, from the share sheet, opens straight on the options page.
///
/// The format choices start from the saved ones, then adjust to what the link offers. Adjusting never
/// changes the saved choices, so one link's limits (a 480p video, an audio-only source) don't carry over
/// to the next link. Choices the user picks here are saved, except the audio track, which belongs to this link.
struct AddLinkSheet: View {
    private enum Page: Hashable { case options }

    @Bindable var store: DownloadStore
    private let initialLink: String
    private let preset: SharePreset
    /// This link's format and quality from the share sheet, until the user picks others.
    @State private var linkKind: MediaKind?
    @State private var linkQuality: Quality?
    @State private var linkAudioTrack: String?
    @State private var presetApplied = false
    @State private var editedLink: String?
    /// The link is being typed, so checking it waits for a pause. One that was shared or pasted is complete.
    @State private var isTyping = false
    /// The places of a playlist's videos that won't be downloaded.
    @State private var skipped: Set<Int> = []
    /// The places of its videos that are already in the library.
    @State private var savedVideos: Set<Int> = []
    /// What this link leads to is already in the library.
    @State private var isSaved = false
    @State private var inspector = LinkInspector()
    @State private var signIns = SignInStore.shared
    @State private var keyboardVisible = false
    @State private var path: [Page]
    @State private var loginSite: Website?
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(store: DownloadStore, link: String, preset: SharePreset = .none, added: @escaping () -> Void) {
        self.store = store
        initialLink = link
        self.preset = preset
        self.added = added
        // A complete link starts on its options; the link page stays one step back for editing.
        _path = State(initialValue: link.isEmpty ? [] : [.options])
    }

    private var link: String {
        get { editedLink ?? initialLink }
        nonmutating set { editedLink = newValue }
    }

    private var validURL: URL? { LinkInput.parse(link) }
    private var website: Website? { validURL.flatMap(Website.init(for:)) }
    /// The link's website where an account is often needed, already saved, or was just asked for.
    private var signInSite: Website? {
        guard let site = website else { return nil }
        let asked = inspector.sourceURL == validURL && inspector.needsSignIn
        return asked || Website.featured.contains(site) || signIns.hasCookies(for: site) ? site : nil
    }
    private var isYouTube: Bool { validURL.flatMap(YouTubeLink.videoID) != nil }
    private var selectedVideos: [PlaylistVideo] {
        availability?.playlist?.videos.filter { !skipped.contains($0.item) } ?? []
    }
    private var hasYouTubeVideos: Bool {
        availability?.playlist?.videos.contains { $0.url.flatMap(YouTubeLink.videoID) != nil } == true
    }
    private var availability: CodecAvailability? { inspector.sourceURL == validURL ? inspector.availability : nil }

    // MARK: - This link's choices

    private var choices: DownloadChoices {
        var options = store.options
        options.audioTrack = linkAudioTrack
        let preferred = DownloadChoices(
            kind: linkKind ?? store.kind, quality: linkQuality ?? store.quality, options: options)
        return availability?.limited(for: .current).adjusting(preferred) ?? preferred
    }
    private var kindChoice: Binding<MediaKind> {
        Binding(
            get: { choices.kind },
            set: {
                linkKind = nil
                store.kind = $0
            })
    }
    private var qualityChoice: Binding<Quality> {
        Binding(
            get: { choices.quality },
            set: {
                linkQuality = nil
                store.quality = $0
            })
    }
    private var optionsChoice: Binding<DownloadOptions> {
        Binding(
            get: { choices.options },
            set: { edited in
                let previous = choices.options
                linkAudioTrack = edited.audioTrack
                store.options = store.options.merging(changesFrom: previous, to: edited).asDefaults
            })
    }

    private var invalidOptions: Bool {
        guard let availability, availability.gallery == nil else { return false }
        if availability.playlist != nil {
            return selectedVideos.isEmpty
                || (hasYouTubeVideos && choices.options.sponsorMode != .off
                    && choices.options.sponsorCategories.isEmpty)
        }
        let current = choices
        return !availability.supports(kind: current.kind, quality: current.quality, options: current.options)
            || (isYouTube && current.options.sponsorMode != .off && current.options.sponsorCategories.isEmpty)
    }
    private var sourceReady: Bool { validURL != nil && availability?.mediaKinds.isEmpty == false }
    private var canDownload: Bool { sourceReady && !invalidOptions }

    var body: some View {
        NavigationStack(path: $path) {
            AddLinkPage {
                LinkSourceCard(
                    link: Binding(get: { link }, set: edit), url: validURL, checked: sourceReady,
                    signInSite: signInSite, focus: $focused, submit: continueToOptions
                ) { site in
                    focused = false
                    loginSite = site
                }
                VStack(spacing: 12) {
                    CohesivePasteButton { value in
                        open(value.trimmingCharacters(in: .whitespacesAndNewlines))
                        focused = false
                    }
                    if !link.isEmpty { clearLinkButton }
                }
                if validURL != nil && !sourceReady {
                    SourceInspectionStatus(inspector: inspector, url: validURL)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(MediaCardStyle(padding: 20))
                }
            }
            .wrathBottomBar {
                if sourceReady {
                    BottomBarActionButton(title: "Next", systemImage: "arrow.right", action: continueToOptions)
                }
            }
            .wrathHideBottomEdge(focused || keyboardVisible)
            .navigationTitle("Add a link").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.wrathCancelTint() }
            }
            .navigationDestination(for: Page.self) { _ in downloadPage }
        }
        // The sheet owns inspection so navigation never cancels or restarts it.
        .task(id: LinkInspectionRequest(url: validURL, revision: inspector.revision, accessRevision: accessRevision)) {
            applyPreset()
            // Track IDs belong to one source, so each link starts from the best track.
            linkAudioTrack = nil
            await inspector.inspect(validURL, context: accessRevision, immediately: !isTyping)
            guard !Task.isCancelled else { return }
            savedVideos = store.savedPlaces(in: availability?.playlist?.videos ?? [])
            skipped = savedVideos
            isSaved = availability?.playlist == nil && validURL.map(store.isSaved) == true
            continueToOptions()
        }
        .sensoryFeedback(.success, trigger: sourceReady) { _, ready in ready }
        .sheet(item: $loginSite) { site in
            SignInView(site: site)
        }
        .presentationDetents([.large]).presentationDragIndicator(.visible).tallSheet()
        .presentationBackground(Color(uiColor: .systemGroupedBackground)).matchesTabs()
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
    }

    /// Saved sign-ins change what a link can return, so they are part of the inspection key.
    private var accessRevision: UUID? { website != nil ? signIns.revision : nil }

    private var downloadPage: some View {
        AddLinkPage {
            if let availability, !availability.mediaKinds.isEmpty {
                let current = choices
                SourcePreview(availability: availability, kind: current.kind, isSaved: isSaved)
                    .modifier(MediaCardStyle(padding: 12))
                if let playlist = validURL.flatMap(YouTubeLink.playlist(containing:)) {
                    PlaylistLinkRow { open(playlist.absoluteString) }
                }
                if let gallery = availability.gallery {
                    GalleryCard(gallery: gallery)
                } else if let playlist = availability.playlist {
                    PlaylistFormatCard(kind: kindChoice, quality: qualityChoice, options: optionsChoice)
                    ExtrasCard(
                        availability: availability, kind: current.kind, isYouTube: hasYouTubeVideos,
                        options: optionsChoice)
                    PlaylistCard(playlist: playlist, saved: savedVideos, skipped: $skipped)
                } else {
                    FormatCard(
                        url: validURL, availability: availability, kind: kindChoice, quality: qualityChoice,
                        options: optionsChoice)
                    ExtrasCard(
                        availability: availability, kind: current.kind, isYouTube: isYouTube, options: optionsChoice)
                }
            } else {
                // A shared link opens here while it is checked; the back button edits it.
                VStack(alignment: .leading, spacing: 12) {
                    Text(validURL?.siteName ?? "Link").font(.headline)
                    SourceInspectionStatus(inspector: inspector, url: validURL)
                    if inspector.needsSignIn, let signInSite {
                        Divider()
                        SignInRow(site: signInSite) { loginSite = signInSite }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(MediaCardStyle(padding: 20))
            }
        }
        .wrathBottomBar {
            if store.addsToUpNext {
                BottomBarActionButton(
                    title: videoCount.map { "Add \($0) to Up Next" } ?? "Add to Up Next",
                    systemImage: "text.badge.plus", enabled: canDownload, action: add)
            } else {
                BottomBarActionButton(
                    title: videoCount.map { "Download \($0)" } ?? "Download", systemImage: "arrow.down.circle",
                    enabled: canDownload, action: add)
            }
        }
        .wrathHideBottomEdge(focused || keyboardVisible)
        .navigationTitle("Download options").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() }.wrathCancelTint() } }
    }

    /// "12 videos", for a playlist with any chosen.
    private var videoCount: String? {
        guard availability?.playlist != nil, !selectedVideos.isEmpty else { return nil }
        return PlaylistCard.count(selectedVideos.count)
    }

    /// Checks another link that is already complete.
    private func open(_ newLink: String) {
        isTyping = false
        link = newLink
    }

    /// The text field changed. A paste adds far more at once than typing does.
    private func edit(_ newLink: String) {
        guard newLink != link else { return }
        isTyping = newLink.count - link.count < 8
        link = newLink
    }

    /// Applies the share sheet's format and quality to this link once, before it is checked.
    private func applyPreset() {
        guard !presetApplied else { return }
        presetApplied = true
        linkKind = preset.kind
        linkQuality = preset.quality
    }

    private func continueToOptions() {
        guard sourceReady else { return }
        focused = false
        if path.isEmpty { path = [.options] }
    }

    private var clearLinkButton: some View {
        Button {
            link = ""
            focused = true
        } label: {
            CapsuleButtonTitle(title: "Clear link")
        }
        .wrathGlassButton(clear: true).wrathButtonShape().controlSize(.large)
        .foregroundStyle(.primary)
    }

    private func add() {
        guard canDownload, let url = validURL else { return }
        let current = choices
        if let availability, availability.playlist != nil {
            store.add(selectedVideos, of: availability.title ?? url.siteName ?? "Playlist", at: url, choices: current)
        } else {
            store.add(
                url, availability: availability, kind: current.kind, quality: current.quality,
                options: current.options)
        }
        added()
        dismiss()
    }
}
