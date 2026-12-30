import SwiftUI
import WrathCore

struct SourcePreview: View {
    let availability: CodecAvailability
    let kind: MediaKind
    let isSaved: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MediaArtwork(url: availability.thumbnail, kind: kind, maxPixelSize: 1200)
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: Look.preview))
            VStack(alignment: .leading, spacing: 6) {
                Text(availability.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Media ready")
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { metadata }
                    VStack(alignment: .leading, spacing: 6) { metadata }
                }.font(.subheadline).foregroundStyle(.secondary)
            }.padding(.horizontal, 4).padding(.bottom, 4)
        }.accessibilityElement(children: .combine)
    }
    @ViewBuilder private var metadata: some View {
        if let author = availability.author, !author.isEmpty {
            Text(author).lineLimit(2)
        }
        if let duration = MediaLabels.duration(availability.duration) {
            Label(duration, systemImage: "clock").monospacedDigit().fixedSize()
        }
        if isSaved { Label("In Library", systemImage: "checkmark.circle").fixedSize() }
    }
}

struct SourceInspectionStatus: View {
    let inspector: LinkInspector
    let url: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if inspector.sourceURL == url, let error = inspector.error {
                Text(error).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Try again", systemImage: "arrow.clockwise") { inspector.revision += 1 }
            } else if inspector.sourceURL == url, inspector.availability != nil {
                Text("No compatible formats were found for this link.").font(.subheadline).foregroundStyle(.secondary)
                Button("Check again", systemImage: "arrow.clockwise") { inspector.revision += 1 }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking available formats…")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One line of an options card. Every row shares this height, so labels, values and arrows line up.
private struct OptionRowStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(maxWidth: .infinity, minHeight: Look.rowHeight, alignment: .leading)
    }
}

/// A setting whose value opens a menu. Values are gray: orange is kept for switches and the main action.
private struct OptionMenuRow<Choices: View>: View {
    let title: String
    let value: String
    @ViewBuilder let choices: Choices

    var body: some View {
        LabeledContent(title) {
            Menu {
                choices
            } label: {
                HStack(spacing: 5) {
                    Text(value).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                // The plain .secondary style would be a faded orange inside a menu's label.
                .foregroundStyle(Color.secondary)
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(title).accessibilityValue(value)
        }
        .modifier(OptionRowStyle())
    }
}

/// One choice in a menu, with a second line about it. A picker's choices show only their first line.
private struct MenuChoice<Value: Equatable>: View {
    let title: String
    var detail: String?
    let value: Value
    @Binding var selection: Value
    /// Grayed out, because the download is to be added to Photos, which wouldn't take it.
    var refusedByPhotos = false

    var body: some View {
        Toggle(isOn: Binding(get: { selection == value }, set: { _ in selection = value })) {
            Text(title)
            if let detail = refusedByPhotos ? "Not supported by Photos" : detail { Text(detail) }
        }
        .disabled(refusedByPhotos)
    }
}

/// Where a download stays when it can't be added to Photos as chosen in Settings.
private struct LibraryOnlyNote: View {
    let kind: MediaKind

    var body: some View {
        if AfterDownload.current == .photos {
            RowDivider()
            Text("Photos doesn’t support \(kind == .audio ? "audio" : "this video"), so it’s only saved in Library.")
                .font(.footnote).foregroundStyle(.secondary).modifier(OptionRowStyle())
        }
    }
}

private struct OptionWarning: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.footnote)
    }
}

extension View {
    fileprivate func optionCard() -> some View {
        font(Look.rowFont).padding(.horizontal, 16).padding(.vertical, Look.rowsInset).modifier(
            MediaCardStyle(padding: 0))
    }
}

/// Video or audio, then the quality, audio track and codecs to save, and the size they come to.
struct FormatCard: View {
    let url: URL?
    let availability: CodecAvailability
    @Binding var kind: MediaKind
    @Binding var quality: Quality
    @Binding var options: DownloadOptions

    var body: some View {
        let limited = availability.limited(for: .current)
        // What the download uses for the automatic choices.
        let used = availability.following(.current, options, kind: kind, quality: quality)
        VStack(spacing: 14) {
            if availability.mediaKinds.count > 1 {
                Picker("Save as", selection: $kind) {
                    ForEach(availability.mediaKinds, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            VStack(spacing: 0) {
                if kind == .video {
                    OptionMenuRow(title: "Quality", value: quality.label) {
                        ForEach(availability.qualities, id: \.self) { choice in
                            MenuChoice(
                                title: choice.label, detail: choice == .best ? bestInPhotos(limited) : nil,
                                value: choice, selection: $quality,
                                refusedByPhotos: !limited.qualities.contains(choice))
                        }
                    }
                }
                if kind == .audio { AudioFormatRows(options: $options) }
                AudioTrackRow(availability: availability, codec: used.audioCodec, options: $options)
                // Converting starts from the best codec, whichever that is.
                if kind == .video || options.audioFormat == .original {
                    CodecRows(
                        kind: kind, quality: quality, availability: availability, limited: limited, options: $options)
                }
                if availability.supports(kind: kind, quality: quality, options: options) {
                    RowDivider()
                    SizeRow(
                        url: url, estimate: availability.estimatedSize(kind: kind, quality: quality, options: used),
                        question: availability.sizeQuestion(kind: kind, quality: quality, options: used))
                    if kind == .audio || availability.photosRefuses(options, quality: quality) {
                        LibraryOnlyNote(kind: kind)
                    }
                }
            }
            .optionCard()
        }
    }

    /// What the best quality comes to when Photos doesn't support the highest one.
    private func bestInPhotos(_ limited: CodecAvailability) -> String? {
        let highest = limited.qualities.first { $0 != .best }
        guard let highest, highest != availability.qualities.first(where: { $0 != .best }) else { return nil }
        return "\(highest.label) for Photos"
    }
}

/// The format shared by a playlist's videos. What each one offers isn't known until its turn, so the quality is
/// a limit, and videos without it are saved in the closest one below.
struct PlaylistFormatCard: View {
    @Binding var kind: MediaKind
    @Binding var quality: Quality
    @Binding var options: DownloadOptions

    var body: some View {
        VStack(spacing: 14) {
            Picker("Save as", selection: $kind) {
                ForEach([MediaKind.video, .audio], id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            if kind == .video {
                OptionMenuRow(title: "Quality", value: quality == .best ? quality.label : "Up to " + quality.label) {
                    Picker("Quality", selection: $quality) {
                        ForEach(Quality.common(including: quality), id: \.self) { Text($0.label).tag($0) }
                    }
                }
                .optionCard()
            } else {
                VStack(spacing: 0) {
                    AudioFormatRows(options: $options)
                    LibraryOnlyNote(kind: .audio)
                }
                .optionCard()
            }
        }
    }
}

/// The file an audio download becomes, and an MP3's bitrate.
private struct AudioFormatRows: View {
    @Binding var options: DownloadOptions

    var body: some View {
        OptionMenuRow(title: "Format", value: options.audioFormat.label) {
            ForEach(AudioFormat.allCases, id: \.self) { format in
                MenuChoice(
                    title: format.label, detail: format.summary, value: format, selection: $options.audioFormat)
            }
        }
        if options.audioFormat == .mp3 {
            RowDivider()
            OptionMenuRow(title: "Bitrate", value: "\(options.mp3Bitrate) kbps") {
                Picker("Bitrate", selection: $options.mp3Bitrate) {
                    ForEach(AudioFormat.mp3Bitrates, id: \.self) { Text("\($0) kbps").tag($0) }
                }
            }
        }
    }
}

extension AudioFormat {
    /// What sets it apart, in a few words.
    fileprivate var summary: String {
        switch self {
        case .original: "The website’s own audio"
        case .mp3: "Plays on everything"
        case .flac: "Lossless, larger files"
        case .wav: "Uncompressed, largest files"
        }
    }
}

/// The result of the choices above it: about how large the saved file will be.
private struct SizeRow: View {
    let url: URL?
    let estimate: ClosedRange<Int64>?
    /// What to ask the website first, when the estimate could be far off.
    let question: SizeQuestion?
    /// Its answers. Nil where it didn't say.
    @State private var measured: [SizeQuestion: Int64?] = [:]

    private var answer: Int64?? { question.flatMap { measured[$0] } }
    private var size: ClosedRange<Int64>? { (answer ?? nil).map { $0...$0 } ?? estimate }

    var body: some View {
        let isMeasuring = question != nil && answer == nil
        let size = size
        LabeledContent("Estimated size") {
            if isMeasuring {
                ProgressView().controlSize(.small).tint(.secondary).accessibilityLabel("Checking")
            } else {
                Text(size.map(TransferLabels.estimate) ?? "Unknown")
                    .monospacedDigit().contentTransition(.numericText())
            }
        }
        .animation(.snappy, value: isMeasuring ? nil : size)
        .accessibilityHint("Before cuts, artwork and subtitles")
        .modifier(OptionRowStyle())
        .task(id: question) { await measure() }
    }

    private func measure() async {
        guard let question, let url, answer == nil else { return }
        // Someone may still be going through the choices.
        if !measured.isEmpty { do { try await Task.sleep(for: .milliseconds(250)) } catch { return } }
        let bytes = try? await MediaEngine.shared.measure(
            question, of: url, cache: AppDirectories.extractorCache, token: OperationToken())
        guard !Task.isCancelled else { return }
        measured[question] = .some(bytes)
    }
}

/// Picks one of the source's separate audio tracks. The row shows just the codec and bitrate; the menu adds
/// each track's sample rate and channels underneath.
private struct AudioTrackRow: View {
    let availability: CodecAvailability
    /// The one the best track is in.
    let codec: AudioCodec
    @Binding var options: DownloadOptions

    var body: some View {
        let tracks = availability.audioTracks(codec: options.audioCodec)
        if let best = availability.audioTracks(codec: codec).first {
            let languages = availability.hasMultipleAudioLanguages
            let current = availability.selectedAudioTrack(options) ?? best
            RowDivider()
            OptionMenuRow(title: "Audio", value: current.label(showingLanguage: languages)) {
                MenuChoice(
                    title: "Best", detail: best.label(showingLanguage: languages), value: String?.none,
                    selection: $options.audioTrack)
                ForEach(tracks) { track in
                    MenuChoice(
                        title: track.label(showingLanguage: languages), detail: track.details, value: track.id,
                        selection: $options.audioTrack)
                }
            }
        }
    }
}

/// Most downloads keep automatic codecs, so a video's two codec menus stay folded behind one row.
private struct CodecRows: View {
    let kind: MediaKind
    let quality: Quality
    let availability: CodecAvailability
    /// What can be chosen of `availability`.
    let limited: CodecAvailability
    @Binding var options: DownloadOptions
    @State private var expanded = false

    private var supported: Bool { availability.supports(kind: kind, quality: quality, options: options) }
    private var hasAudio: Bool { availability.mediaKinds.contains(.audio) }
    private var summary: String {
        let chosen = [
            options.videoCodec == .automatic ? nil : options.videoCodec.label,
            options.audioCodec == .automatic ? nil : options.audioCodec.label,
        ].compactMap { $0 }
        return chosen.isEmpty ? "Automatic" : chosen.joined(separator: " · ")
    }

    var body: some View {
        RowDivider()
        if kind == .video && hasAudio {
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Text("Codecs").foregroundStyle(Color.primary)
                    Spacer(minLength: 12)
                    if !expanded { Text(summary).lineLimit(1) }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
                }
                .foregroundStyle(Color.secondary)
                .modifier(OptionRowStyle()).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Codecs").accessibilityValue(summary)
            .accessibilityHint(expanded ? "Hides the codec choices" : "Shows the codec choices")
            if expanded || !supported {
                RowDivider()
                videoCodec
                RowDivider()
                audioCodec
            }
        } else if kind == .video {
            videoCodec
        } else {
            audioCodec
        }
        if !supported {
            RowDivider()
            OptionWarning(text: "Choose compatible codecs or another quality.").modifier(OptionRowStyle())
        }
    }

    private var videoCodec: some View {
        OptionMenuRow(title: "Video codec", value: options.videoCodec.label) {
            let accepted = limited.videoCodecs(quality: quality)
            ForEach(availability.videoCodecs(quality: quality), id: \.self) { codec in
                MenuChoice(
                    title: codec.label, value: codec, selection: $options.videoCodec,
                    refusedByPhotos: !accepted.contains(codec))
            }
        }
    }

    private var audioCodec: some View {
        OptionMenuRow(title: "Audio codec", value: options.audioCodec.label) {
            Picker("Audio codec", selection: $options.audioCodec) {
                ForEach(
                    availability.audioCodecs(kind: kind, quality: quality, videoCodec: options.videoCodec), id: \.self
                ) { Text($0.label).tag($0) }
            }
        }
    }
}

/// What to add to or cut from the saved file. Hidden when the link offers none of it.
struct ExtrasCard: View {
    let availability: CodecAvailability
    let kind: MediaKind
    let isYouTube: Bool
    @Binding var options: DownloadOptions

    private var hasSubtitles: Bool { kind == .video && !availability.subtitles.isEmpty }

    var body: some View {
        if availability.thumbnailAvailable || hasSubtitles || isYouTube {
            DetailCardSection(title: "Extras") {
                VStack(spacing: 0) {
                    if availability.thumbnailAvailable {
                        Toggle("Embed thumbnail", isOn: $options.embedThumbnail).modifier(OptionRowStyle())
                    }
                    if hasSubtitles {
                        if availability.thumbnailAvailable { RowDivider() }
                        subtitles
                    }
                    if isYouTube {
                        if availability.thumbnailAvailable || hasSubtitles { RowDivider() }
                        SponsorRows(options: $options)
                    }
                }
                .optionCard()
            }
        }
    }

    /// Off, or the language to embed.
    private var subtitleChoice: Binding<String?> {
        Binding(
            get: { options.embedSubtitles ? options.subtitleTrack : nil },
            set: { track in
                var edited = options
                edited.embedSubtitles = track != nil
                if let track { edited.subtitleTrack = track }
                options = edited
            })
    }

    private var subtitles: some View {
        let track = availability.subtitles.first { $0.id == options.subtitleTrack }
        return OptionMenuRow(
            title: "Subtitles", value: options.embedSubtitles ? track?.label ?? "Automatic" : "Off"
        ) {
            Picker("Subtitles", selection: subtitleChoice) {
                Text("Off").tag(String?.none)
                Text("Automatic").tag(String?.some("automatic"))
                ForEach(availability.subtitles) { track in Text(track.label).tag(String?.some(track.id)) }
            }
        }
    }
}

private struct SponsorRows: View {
    @Binding var options: DownloadOptions

    var body: some View {
        Toggle(
            "SponsorBlock",
            isOn: Binding(
                get: { options.sponsorMode != .off },
                set: { options.sponsorMode = $0 ? .remove : .off })
        )
        .accessibilityHint("Remove selected segments when enabled")
        .modifier(OptionRowStyle())
        if options.sponsorMode != .off {
            RowDivider()
            NavigationLink {
                categories
            } label: {
                HStack(spacing: 5) {
                    Text("Categories").foregroundStyle(Color.primary)
                    Spacer(minLength: 12)
                    if options.sponsorCategories.isEmpty {
                        OptionWarning(text: "Required")
                    } else {
                        Text("\(options.sponsorCategories.count) selected")
                    }
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                }
                .foregroundStyle(Color.secondary)
                .modifier(OptionRowStyle()).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var categories: some View {
        List {
            Section {
                ForEach(SponsorCategory.allCases, id: \.self) { category in
                    Toggle(
                        category.label,
                        isOn: Binding(
                            get: { options.sponsorCategories.contains(category) },
                            set: { enabled in
                                if enabled {
                                    options.sponsorCategories.insert(category)
                                } else {
                                    options.sponsorCategories.remove(category)
                                }
                            }))
                }
            } footer: {
                if options.sponsorCategories.isEmpty { OptionWarning(text: "Choose at least one category.") }
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Segment categories").navigationBarTitleDisplayMode(.inline)
    }
}
