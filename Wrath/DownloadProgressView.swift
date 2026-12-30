import SwiftUI
import WrathCore

struct DownloadProgressView: View {
    let item: JobItem
    let cancel: () -> Void
    let togglePause: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transferring: Bool { item.job.state == .downloading }
    private var symbol: String {
        if item.isPaused { return "pause" }
        return switch item.job.state {
        case .queued, .resolving: "link"
        case .downloading: "arrow.down"
        case .processing: "wand.and.stars"
        case .completed: "checkmark"
        case .failed: "exclamationmark.triangle"
        case .cancelled: "xmark"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            DownloadHeader(item: item)
            Label(item.status, systemImage: symbol)
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.orange.opacity(0.1), in: Capsule())
            // Its numbers change several times a second, and nothing else here does.
            DownloadTransfer(item: item)
            if item.job.kind == .images, item.job.state == .downloading {
                Text(item.preparationLabel).font(.footnote).foregroundStyle(.secondary)
            }
            if let notice = item.backgroundNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("background-download-notice")
            }
            if transferring {
                Button(action: togglePause) {
                    CapsuleButtonTitle(
                        title: item.isPaused ? "Resume download" : "Pause download",
                        systemImage: item.isPaused ? "play.fill" : "pause.fill")
                }
                .wrathGlassButton().buttonBorderShape(.capsule).controlSize(.large)
                .accessibilityIdentifier("pause-download")
            }
            Button(role: .destructive, action: cancel) {
                CapsuleButtonTitle(title: "Cancel download")
            }
            .wrathGlassButton(clear: true).buttonBorderShape(.capsule).controlSize(.large)
            .foregroundStyle(.primary)
            .disabled(!item.job.state.isActive)
            .accessibilityIdentifier("cancel-download")
        }.foregroundStyle(.primary).modifier(MediaCardStyle())
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: item.job.state)
    }
}

/// How far the download is: its stage, amount, bar, speed and time left.
private struct DownloadTransfer: View {
    let item: JobItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Working, rather than paused or over.
    private var isMoving: Bool { item.job.state.isActive && !item.isPaused }
    private var stage: String {
        if item.isPaused { return "Download paused" }
        return switch item.job.state {
        case .queued, .resolving: item.preparationLabel
        case .downloading, .processing: item.phase.label
        case .completed, .failed, .cancelled: item.status
        }
    }

    var body: some View {
        let status = item.status
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                if item.job.state == .downloading {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            progressLabel
                            Spacer(minLength: 12)
                            byteCount
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            progressLabel
                            byteCount
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text(stage).font(.subheadline.weight(.medium))
                        Spacer(minLength: 12)
                        if item.progressKnown {
                            progressLabel
                        } else if isMoving {
                            // It has no baseline of its own, so its middle goes beside the middle of the letters.
                            ProgressView().controlSize(.small).accessibilityLabel(status)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                        }
                    }
                }
                if item.progressKnown || item.job.state == .completed {
                    ProgressView(value: item.job.state == .completed ? 1 : item.clampedProgress)
                        .progressViewStyle(.linear).tint(.orange)
                        .animation(reduceMotion ? nil : .linear(duration: 0.25), value: item.progress)
                        .accessibilityLabel(status + " progress")
                        .accessibilityIdentifier("download-progress-bar")
                } else if !isMoving {
                    Capsule().fill(Color.orange.opacity(0.16)).frame(height: 5)
                        .accessibilityElement().accessibilityLabel(status + " progress")
                        .accessibilityValue("Total unavailable")
                        .accessibilityIdentifier("download-progress-bar")
                } else {
                    IndeterminateDownloadBar()
                        .accessibilityElement().accessibilityLabel(status + " progress")
                        .accessibilityValue("In progress; total unavailable")
                        .accessibilityIdentifier("download-progress-bar")
                }
            }
            if item.job.state == .downloading {
                Divider()
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 10) {
                        speedMetric
                        timeMetric
                    }
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        speedMetric
                        timeMetric
                    }
                }
            }
        }
    }

    private var speedMetric: some View {
        DownloadMetric(
            title: "Speed", symbol: "arrow.down",
            value: item.speed > 0 ? MediaLabels.bytes(Int64(item.speed)) + "/s" : "—")
    }
    private var timeMetric: some View {
        DownloadMetric(
            title: "Time left", symbol: "clock",
            value: item.progressKnown ? item.eta.flatMap { TransferLabels.timeLeft($0) } ?? "—" : "—")
    }

    @ViewBuilder private var progressLabel: some View {
        if item.progressKnown {
            Text(item.clampedProgress, format: .progress)
                .font(.title2.weight(.semibold)).monospacedDigit().accessibilityHidden(true)
        } else if item.isPaused {
            Text("Download paused").font(.subheadline.weight(.medium))
        } else {
            // Beside the text rather than in a stack with it, where the spinner would move the baseline.
            Text("Downloading…").font(.subheadline.weight(.medium)).padding(.leading, 28)
                .overlay(alignment: .leading) { ProgressView().controlSize(.small) }
        }
    }
    private var byteCount: some View {
        Text(
            item.expectedBytes > 0
                ? MediaLabels.bytes(item.receivedBytes) + " / "
                    + TransferLabels.total(item.expectedBytes, isEstimate: item.expectedIsEstimate)
                : "\(MediaLabels.bytes(item.receivedBytes)) downloaded"
        )
        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}

/// The picture, title and quality of a download.
private struct DownloadHeader: View {
    let item: JobItem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MediaArtwork(url: item.downloadArtwork, kind: item.job.kind, maxPixelSize: 1200).id(item.id)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 6) {
                Text(item.downloadTitle).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text([item.downloadSource, item.downloadQuality].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct IndeterminateDownloadBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moving = false
    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Color.orange.opacity(0.16))
                .overlay(alignment: .leading) {
                    if reduceMotion {
                        Capsule().fill(Color.orange.opacity(0.45))
                    } else {
                        Capsule().fill(.orange)
                            .frame(width: geometry.size.width * 0.3)
                            .offset(x: moving ? geometry.size.width : -geometry.size.width * 0.3)
                            .animation(.linear(duration: 1.3).repeatForever(autoreverses: false), value: moving)
                    }
                }
        }
        .frame(height: 5).clipShape(Capsule())
        .onAppear { moving = true }
        .onDisappear { moving = false }
    }
}

extension JobItem {
    fileprivate var status: String {
        if isPaused { return "Paused" }
        return switch job.state {
        case .queued, .resolving: "Preparing"
        case .downloading: "Downloading"
        case .processing: "Finishing"
        // Seen for a moment while the sheet closes.
        case .completed: "Saved"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
    var downloadTitle: String {
        if [.resolving, .queued, .failed].contains(job.state), let title = job.codecAvailability?.title, !title.isEmpty
        {
            return title
        }
        return job.title
    }
    var downloadArtwork: URL? { job.thumbnail ?? job.codecAvailability?.thumbnail }
    /// Who published it, or the website when the source names nobody. Nil while the title is the website's name too.
    var downloadSource: String? {
        let author = [job.author, job.codecAvailability?.author ?? ""].first { !$0.isEmpty }
        let source = author ?? job.sourceURL.siteName
        return source == downloadTitle ? nil : source
    }
    var downloadQuality: String {
        switch job.kind {
        case .images: return "Original quality"
        case .video: return job.quality.label
        case .audio:
            let options = job.effectiveOptions
            if options.audioFormat != .original {
                return options.audioFormat.label + (options.audioFormat == .mp3 ? " · \(options.mp3Bitrate) kbps" : "")
            }
            let track = job.codecAvailability?.effectiveAudioTrack(options)
            return track?.label(showingLanguage: false) ?? "Original quality"
        }
    }
    private var galleryKind: String {
        guard let gallery = job.codecAvailability?.gallery, gallery.videos > 0 else { return "Photos" }
        return gallery.videos == gallery.count ? "Videos" : "Photos and videos"
    }
    var downloadFormat: String {
        (job.kind == .images ? galleryKind : job.kind.rawValue.capitalized) + " · " + downloadQuality
    }
}

private struct DownloadMetric: View {
    let title: String
    let symbol: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}
