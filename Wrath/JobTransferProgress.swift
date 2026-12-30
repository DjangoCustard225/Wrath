import Foundation
import WrathCore

/// Turns the tracks' separate transfer events into one download's progress, speed and time left.
@MainActor final class JobTransferProgress {
    private let item: JobItem
    private var bytes: [Int64]
    private var totals: [Int64]
    private var estimated: [Bool]
    private var lastTime = ProcessInfo.processInfo.systemUptime
    private var meter = TransferPresentationMeter()
    private var upstreamSpeed: Double?
    private var upstreamETA: Double?
    private var lastProgressTime = ProcessInfo.processInfo.systemUptime

    init(item: JobItem, tracks: [MediaTrack]) {
        self.item = item
        bytes = Array(repeating: 0, count: tracks.count)
        // Use declared sizes until upstream supplies updated transfer totals.
        totals = tracks.map { max(0, $0.bytes ?? $0.estimate ?? 0) }
        estimated = tracks.map { $0.bytes == nil }
    }

    func update(index: Int, bytes: Int64, total: Int64, isEstimate: Bool, speed: Double?, eta: Double?) {
        guard item.job.state == .downloading, !item.isPaused else { return }
        guard self.bytes.indices.contains(index) else { return }
        self.bytes[index] = max(self.bytes[index], bytes)
        if total > 0 {
            totals[index] = total
            estimated[index] = isEstimate
        }
        // Only the size of a track whose turn comes later.
        guard bytes > 0 else { return refresh() }
        upstreamSpeed = speed
        upstreamETA = eta
        lastProgressTime = ProcessInfo.processInfo.systemUptime
        refresh()
    }

    func refresh() {
        guard item.job.state == .downloading else { return }
        if item.isPaused {
            meter = TransferPresentationMeter()
            lastTime = ProcessInfo.processInfo.systemUptime
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastTime
        guard elapsed >= 0.25 else { return }
        let received = self.bytes.reduce(0, +)
        let expected = totals.reduce(0, +)
        let snapshot = meter.sample(bytes: received, total: totals.allSatisfy({ $0 > 0 }) ? expected : nil, time: now)
        item.receivedBytes = snapshot.received
        item.expectedBytes = snapshot.total ?? 0
        item.expectedIsEstimate = estimated.contains(true)
        item.progressKnown = snapshot.fraction != nil
        item.progress = snapshot.fraction ?? 0
        let fresh = now - lastProgressTime < 2
        item.speed = fresh ? (upstreamSpeed ?? snapshot.speed) : snapshot.speed
        // The website's own estimate is for one track, so it is only used while the size of the others is unknown.
        let left = snapshot.total.map { Double(max(0, $0 - snapshot.received)) }
        let estimate = upstreamSpeed.flatMap { speed in speed > 1 ? left.map { $0 / speed } : nil }
        item.eta = fresh ? estimate ?? upstreamETA ?? snapshot.eta : snapshot.eta
        lastTime = now
    }
}
