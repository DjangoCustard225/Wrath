import Foundation
import Testing

@testable import WrathCore

@Suite struct AppSheetPresentationTests {
    @Test func waitsForTheOutgoingSheetBeforePresentingTheNext() {
        var presentation = AppSheetPresentation()
        presentation.present(.addLink)
        #expect(presentation.sheet == .addLink)
        presentation.didAppear()
        presentation.present(.login(.instagram))
        #expect(presentation.sheet == nil)
        #expect(presentation.isDismissing)
        presentation.didDismiss()
        #expect(presentation.sheet == .login(.instagram))
        #expect(!presentation.isDismissing)
    }

    @Test func downloadsFromUpNextDoNotInterrupt() {
        let first = UUID()
        var presentation = AppSheetPresentation()
        presentation.downloadChanged(first)
        presentation.didAppear()
        presentation.downloadChanged(UUID(), presenting: false)
        // The first download's progress closes rather than showing another download's details.
        #expect(presentation.sheet == nil)
        presentation.didDismiss()
        #expect(presentation.sheet == nil)
        presentation.present(.addLink)
        presentation.downloadChanged(UUID(), presenting: false)
        #expect(presentation.sheet == .addLink)
    }

    @Test func followsTheActiveDownload() {
        let id = UUID()
        var presentation = AppSheetPresentation()
        presentation.downloadChanged(id)
        #expect(presentation.sheet == .download(id))
        presentation.didAppear()
        presentation.downloadChanged(nil)
        #expect(presentation.sheet == nil)
        presentation.didDismiss()
        #expect(presentation.sheet == nil)
    }

    @Test func closesASheetOnlyOnceItHasOpened() {
        var presentation = AppSheetPresentation()
        // A download that fails while its sheet is still sliding up.
        presentation.downloadChanged(UUID())
        presentation.downloadChanged(nil)
        #expect(presentation.sheet != nil)
        presentation.didAppear()
        #expect(presentation.sheet == nil && presentation.isDismissing)
        presentation.didDismiss()
        #expect(presentation.sheet == nil && !presentation.isDismissing)
        // The next sheet starts afresh, and the last one asked for wins.
        presentation.present(.addLink)
        presentation.present(.login(.instagram))
        presentation.present(.addLink)
        presentation.didAppear()
        #expect(presentation.sheet == .addLink)
    }

    @Test func theUserCanCloseASheetAtAnyTime() {
        var presentation = AppSheetPresentation()
        presentation.present(.addLink)
        presentation.dismiss()
        #expect(presentation.sheet == nil && presentation.isDismissing)
    }
}

@Suite struct TransferPresentationMeterTests {
    @Test func reportsSpeedAndETAAfterEnoughSamples() throws {
        var meter = TransferPresentationMeter()
        let start = meter.sample(bytes: 0, total: 1_000, time: 0)
        #expect(start.speed == 0)
        #expect(start.eta == nil)
        let later = meter.sample(bytes: 400, total: 1_000, time: 2)
        #expect(later.speed == 200)
        #expect(try #require(later.eta) == 3)
        #expect(later.fraction == 0.4)
    }

    @Test func restartsWhenBytesGoBackwards() {
        var meter = TransferPresentationMeter()
        _ = meter.sample(bytes: 500, total: nil, time: 0)
        let reset = meter.sample(bytes: 100, total: nil, time: 3)
        #expect(reset.speed == 0)
        #expect(reset.fraction == nil)
    }
}

@Suite struct BackgroundDownloadProgressTests {
    private func downloading(known: Bool = true, paused: Bool = false, hide: Bool = false) -> BackgroundDownloadProgress
    {
        BackgroundDownloadProgress(
            title: "Clip", state: .downloading, fraction: 0.42, known: known, phase: .preparing, paused: paused,
            receivedBytes: 42_000_000, expectedBytes: known ? 100_000_000 : 0, speed: 2_000_000, eta: 80,
            hideDetails: hide)
    }

    @Test func describesATransferInParts() throws {
        let progress = downloading()
        #expect(progress.fraction == 0.42)
        #expect(try #require(progress.transferred).contains(" of "))
        #expect(try #require(progress.rate).hasSuffix("/s"))
        #expect(progress.remaining == "1m 20s left")
        // The system's own progress keeps the last tenth for processing.
        #expect(progress.completed == 378 && progress.total == 1_000)
    }

    @Test func leavesOutWhatIsUnknownOrStopped() throws {
        let unknown = downloading(known: false)
        #expect(unknown.fraction == nil && unknown.remaining == nil)
        #expect(try !#require(unknown.transferred).contains(" of "))
        let paused = downloading(paused: true)
        #expect(paused.rate == nil && paused.remaining == nil && paused.fraction == 0.42)
    }

    @Test func limitsTextByBytesWithoutSplittingCharacters() {
        #expect("Short".limited(toBytes: 240) == "Short")
        #expect("👨‍👩‍👧‍👦👨‍👩‍👧‍👦".limited(toBytes: 30) == "👨‍👩‍👧‍👦")
    }

    @Test func hidesTheTitleWithAppLock() {
        let hidden = downloading(hide: true)
        #expect(hidden.title == BackgroundDownloadProgress.privateTitle && hidden.hidesDetails)
    }

    @Test func mapsStatesToSystemProgress() {
        let resolving = BackgroundDownloadProgress(
            title: "Clip", state: .resolving, fraction: 0, known: false, phase: .preparing, paused: false,
            receivedBytes: 0)
        #expect(resolving.total == -1)
        #expect(resolving.subtitle == "Finding media")

        let downloading = BackgroundDownloadProgress(
            title: "Clip", state: .downloading, fraction: 0.5, known: true, phase: .preparing, paused: false,
            receivedBytes: 10)
        #expect(downloading.total == 1_000)
        #expect(downloading.completed == 450)

        let hidden = BackgroundDownloadProgress(
            title: "Private", state: .completed, fraction: 1, known: true, phase: .saving, paused: false,
            receivedBytes: 0, hideDetails: true)
        #expect(hidden.title == "Wrath download")
        #expect(hidden.completed == hidden.total)
    }

    @Test func neverStandsStillOrGoesBack() {
        func at(_ fraction: Double, known: Bool = true) -> BackgroundDownloadProgress {
            BackgroundDownloadProgress(
                title: "Clip", state: .downloading, fraction: fraction, known: known, phase: .preparing, paused: false,
                receivedBytes: 5_000)
        }
        let progress = Progress(totalUnitCount: 0)
        var pace = SteadyProgress(now: 0)
        pace.show(at(0, known: false), on: progress, now: 0)
        #expect((progress.totalUnitCount, progress.completedUnitCount) == (-1, 5_000))
        pace.show(at(0.5), on: progress, now: 1)
        #expect((progress.totalUnitCount, progress.completedUnitCount) == (1_000, 450))
        pace.show(at(0.4), on: progress, now: 2)
        #expect(progress.completedUnitCount == 450)
        // Quiet for a while, so it moves by itself.
        pace.show(at(0.5), on: progress, now: 4)
        #expect(progress.completedUnitCount == 461)
        pace.show(at(0.6), on: progress, now: 5)
        #expect(progress.completedUnitCount == 540)
    }

    @Test func heartbeatNeverFinishesTheTask() {
        var completed: Int64 = 900
        for _ in 0..<2_000 { completed = BackgroundDownloadProgress.heartbeat(completed: completed, total: 1_000) }
        #expect(completed == 999)
        #expect(BackgroundDownloadProgress.heartbeat(completed: 900, total: 1_000) == 902)
        #expect(BackgroundDownloadProgress.heartbeat(completed: 5, total: -1) == 6)
    }
}

@Suite struct BackgroundTaskIdentityTests {
    private let renamed = "app.wrath.downloader.ABC123"
    private let shipped = ["app.wrath.downloader.download.*"]

    @Test func prefixFollowsTheRunningBundle() {
        #expect(BackgroundTaskIdentity.prefix(bundleIdentifier: renamed) == renamed + ".download.")
        #expect(BackgroundTaskIdentity.prefix(bundleIdentifier: nil) == "app.wrath.downloader.download.")
    }

    @Test func checksPermittedIdentifiersLikeTheScheduler() {
        #expect(BackgroundTaskIdentity.isPermitted("app.wrath.downloader.download.x", by: shipped))
        #expect(!BackgroundTaskIdentity.isPermitted(renamed + ".download.x", by: shipped))
        #expect(BackgroundTaskIdentity.isPermitted("exact", by: ["exact"]))
    }

    @Test func patchedInfoPermitsTheRenamedBundle() throws {
        let info: [String: Any] = ["CFBundleIdentifier": renamed, BackgroundTaskIdentity.infoKey: shipped]
        let patched = BackgroundTaskIdentity.patchedInfo(info, runningIdentifier: renamed)
        #expect(patched["CFBundleIdentifier"] as? String == BackgroundTaskIdentity.originalBundleIdentifier)
        let permitted = try #require(patched[BackgroundTaskIdentity.infoKey] as? [String])
        #expect(BackgroundTaskIdentity.isPermitted(renamed + ".download.x", by: permitted))
        #expect(BackgroundTaskIdentity.isPermitted(renamed + ".DownloadLinkIntent.x", by: permitted))
        #expect(BackgroundTaskIdentity.isPermitted("app.wrath.downloader.download.x", by: permitted))

        let ext = BackgroundTaskIdentity.patchedExtensionInfo(
            ["CFBundleIdentifier": renamed + ".Share"], runningIdentifier: renamed)
        #expect(ext["CFBundleIdentifier"] as? String == "app.wrath.downloader.Share")
    }
}
