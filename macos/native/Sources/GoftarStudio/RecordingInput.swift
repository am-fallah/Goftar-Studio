// The audio tap only hands off one short, immutable buffer. The lock protects
// admission and ordering, never conversion, disk I/O, recognition or UI work.
import Foundation
import GoftarKit

final class RecordingInput: @unchecked Sendable {
    struct Update: Sendable {
        let count: Int
        let waveform: WaveformSnapshot
        let issue: RecordingIssue?
    }

    let journal: RecordingJournal
    let updates: AsyncStream<Update>
    private let events: AsyncStream<Update>.Continuation
    private let queue: DispatchQueue
    private let availableBytes: Int64?
    private let gate = NSLock()
    private var epoch: UUID?
    private var closed = false
    private var pendingBuffers = 0
    private var pendingSamples = 0

    // Access only on queue.
    private var count = 0
    private var synced = 0
    private var meter = WaveformLevels()
    private var issue: RecordingIssue?

    init(journal: RecordingJournal,
         queue: DispatchQueue = DispatchQueue(label: "goftar.recording.write", qos: .userInitiated),
         availableBytes: Int64? = nil) {
        self.journal = journal
        self.queue = queue
        self.availableBytes = availableBytes
        (updates, events) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func activate(_ id: UUID) {
        gate.withLock { if !closed { epoch = id } }
    }

    @discardableResult
    func submit(_ samples: [Float], id: UUID) -> Bool {
        guard !samples.isEmpty else { return false }
        return gate.withLock {
            guard epoch == id, !closed else { return false }
            // Never drop a buffer and then silently splice later audio onto it.
            // Stop at the last contiguous prefix if storage cannot keep up.
            guard pendingBuffers < 48, samples.count <= 32_000 - pendingSamples else {
                interruptLocked(.backlog)
                return false
            }
            pendingBuffers += 1
            pendingSamples += samples.count
            queue.async { [self] in
                defer {
                    gate.withLock {
                        pendingBuffers -= 1
                        pendingSamples -= samples.count
                    }
                }
                guard issue == nil else { return }
                do {
                    try journal.append(samples, at: count)
                    count += samples.count
                    meter.ingest(samples: samples, barSamples: WaveformLevels.liveWindow)
                    if count - synced >= 16_000 {
                        try sync()
                        try journal.checkSpace(samples: count, availableBytes: availableBytes)
                    }
                    publish()
                } catch { fail(error) }
            }
            return true
        }
    }

    func interrupt(_ message: String, id: UUID) {
        gate.withLock {
            guard epoch == id, !closed else { return }
            interruptLocked(.interrupted(message))
        }
    }

    private func interruptLocked(_ reason: RecordingIssue) {
        closed = true
        epoch = nil
        queue.async { self.fail(reason) }
    }

    // A fence after the last admitted buffer. A resumed tap gets a new ID so
    // callbacks from a removed tap cannot leak into the resumed recording.
    func pause() {
        gate.withLock {
            guard !closed, epoch != nil else { return }
            epoch = nil
            queue.async { [self] in
                do { try sync() } catch { fail(error) }
            }
        }
    }

    func finish() {
        gate.withLock {
            closed = true
            epoch = nil
            queue.async { [self] in
                do { try sync() } catch { fail(error) }
                publish()
                events.finish()
            }
        }
    }

    private func sync() throws {
        if count != synced {
            try journal.synchronize()
            synced = count
        }
    }

    private func fail(_ error: Error) {
        guard issue == nil else { return }
        gate.withLock { closed = true; epoch = nil }
        issue = error as? RecordingIssue ?? .write
        // A short write may have persisted additional complete samples.
        if let n = try? journal.sampleCount(), n > count {
            if let prefix = try? journal.source(through: n).read(count..<n) {
                meter.ingest(samples: prefix, barSamples: WaveformLevels.liveWindow)
            }
            count = n
        }
        publish()
    }

    private func publish() {
        events.yield(Update(count: count, waveform: meter.snapshot, issue: issue))
    }

    #if GOFTAR_REVIEW
    // Accelerated test sources have no wall-clock pacing. Await the same
    // writer without an fsync per test buffer or an unbounded fixture queue.
    func written() async -> Int {
        await withCheckedContinuation { result in
            queue.async { result.resume(returning: self.count) }
        }
    }
    #endif
}
