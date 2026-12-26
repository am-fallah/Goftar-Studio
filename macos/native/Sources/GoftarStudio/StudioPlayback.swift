// Audio for a single Studio project. No output graph is created until Play.
// The overview, player and recognition share one timeline and the same audio track.
import AppKit
import AVFoundation
import Combine
import GoftarKit

@MainActor
final class StudioPlayback: ObservableObject {
    enum Status { case none, preparing, ready, playing, unavailable, outputFailed }
    @Published private(set) var status: Status = .none
    @Published private(set) var seconds: Double = 0
    private(set) var overview: WaveformSnapshot = .empty
    private(set) var projectID: String?
    private var pcm: PCMSource?
    private var token: CancelToken?
    private var preparation: Task<Void, Never>?
    private var audio: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var clock: Timer?
    private var routeObserver: NSObjectProtocol?
    private var generation = 0
    private var startFrame = 0
    private var scheduled = 0
    private var frame = 0
    private static let rate = 16_000.0
    var duration: Double { pcm?.duration ?? 0 }
    var progress: Double { duration > 0 ? seconds / duration : 0 }
    var hasAudio: Bool { pcm != nil }
    var playing: Bool { status == .playing }

    func prepare(_ project: Project?) {
        close()
        guard let project, let path = project.mediaPath, !path.isEmpty else { return }
        projectID = project.id
        status = .preparing
        let request = CancelToken()
        token = request
        let url = URL(fileURLWithPath: path)
        let ordinal = project.mediaAudioIndex
        preparation = Task.detached(priority: .utility) { [weak self] in
            do {
                let info = try await AudioDecoder.inspect(url: url, token: request)
                let track = ordinal.flatMap { index in info.streams.first { $0.audioIndex == index } }
                guard ordinal == nil || track != nil else { throw AudioError.unavailableTrack }
                let decoded = try await AudioDecoder.decode(url: url, streamIndex: track?.id,
                                                              token: request, inspection: info)
                let graph = try WaveformSnapshot.overview(decoded.pcm)
                try Task.checkCancellation()
                await self?.finish(request, decoded.pcm, graph)
            } catch {
                if !request.isCancelled { await self?.finish(request, nil, .empty) }
            }
        }
    }

    private func finish(_ request: CancelToken, _ samples: PCMSource?, _ graph: WaveformSnapshot) {
        guard token === request, !request.isCancelled else { return }
        preparation = nil
        token = nil
        pcm = samples
        overview = graph
        status = samples == nil ? .unavailable : .ready
    }

    func close() {
        token?.cancel()
        token = nil
        preparation?.cancel()
        preparation = nil
        stopGraph()
        projectID = nil
        pcm = nil
        overview = .empty
        setPosition(0)
        status = .none
    }

    func seek(to value: Double) {
        guard value.isFinite, let pcm else { return }
        let resume = playing
        if resume { stopGraph() }
        setPosition(min(pcm.count, Int((max(0, min(pcm.duration, value)) * Self.rate).rounded())))
        status = .ready
        if resume, frame < pcm.count { play() }
    }

    func play() {
        guard !playing, let pcm, pcm.count > 0 else { return }
        if frame == pcm.count { setPosition(0) }
        let graph = AVAudioEngine()
        let player = AVAudioPlayerNode()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1),
              graph.outputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            status = .outputFailed
            return
        }
        graph.attach(player)
        graph.connect(player, to: graph.mainMixerNode, format: format)
        #if GOFTAR_REVIEW
        // Exercise actual scheduling silently in automated local checks.
        if CommandLine.arguments.contains("--snapshot") { player.volume = 0 }
        #endif
        audio = graph
        node = player
        generation &+= 1
        let epoch = generation
        startFrame = frame
        scheduled = frame
        do {
            // At most three 500 ms buffers in flight. Reads stay off the audio render thread.
            for _ in 0..<3 { try enqueue(epoch) }
            try graph.start()
            player.play()
            status = .playing
            routeObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                object: graph, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.generation == epoch else { return }
                        self.pause()
                    }
                }
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.synchronise() }
            }
            clock = timer
            RunLoop.main.add(timer, forMode: .common)
        } catch { failOutput() }
    }

    func pause() {
        guard playing else { return }
        synchronise()
        stopGraph()
        status = .ready
    }

    private func enqueue(_ epoch: Int) throws {
        guard epoch == generation, let pcm, scheduled < pcm.count, let node else { return }
        let end = min(pcm.count, scheduled + 8_000)
        let samples = try pcm.read(scheduled..<end)
        let size = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: node.outputFormat(forBus: 0), frameCapacity: size),
              let channel = buffer.floatChannelData?[0] else { throw AudioError.invalidMedia }
        buffer.frameLength = size
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        scheduled = end
        let last = end == pcm.count
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == epoch, self.playing else { return }
                if last {
                    self.stopGraph()
                    self.setPosition(end)
                    self.status = .ready
                } else {
                    do { try self.enqueue(epoch) } catch { self.failOutput() }
                }
            }
        }
    }

    private func setPosition(_ position: Int) {
        frame = position
        seconds = Double(position) / Self.rate
    }

    private func synchronise() {
        guard playing, let node, let stamp = node.lastRenderTime,
              let local = node.playerTime(forNodeTime: stamp), local.isSampleTimeValid, local.sampleRate > 0 else { return }
        let rendered = Double(local.sampleTime) * Self.rate / local.sampleRate
        let now = min(scheduled, startFrame + Int(rendered))
        if now > frame { setPosition(now) }
    }

    private func failOutput() {
        stopGraph()
        status = .outputFailed
    }

    private func stopGraph() {
        generation &+= 1
        clock?.invalidate()
        clock = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        node?.stop()
        audio?.stop()
        node = nil
        audio = nil
    }
}
