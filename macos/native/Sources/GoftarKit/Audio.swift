// AVAudioEngine microphone capture, input devices and recording persistence.
import Foundation
import AppKit
import AVFoundation
import CoreMedia
import CoreAudio
import Darwin

public enum AudioError: Error, LocalizedError, Sendable {
    case noAudioTrack, invalidMedia, unavailableTrack, unsupportedCodec, storage, readerUnavailable
    case unsupported(String)
    case decodeFailed(String)
    case cancelled
    case microphoneDenied
    case microphoneUnavailable
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack: return tr("media.noAudioStream")
        case .invalidMedia: return tr("media.invalid")
        case .unavailableTrack: return tr("media.trackMissing")
        case .unsupportedCodec: return tr("media.unsupportedCodec")
        case .storage: return tr("media.storage")
        case .readerUnavailable: return tr("media.readerUnavailable")
        case .unsupported(let s): return s
        case .decodeFailed(let s): return s
        case .cancelled: return "Cancelled"
        case .microphoneDenied: return tr("live.micDeniedBody")
        case .microphoneUnavailable: return tr("live.inputUnavailable")
        case .captureFailed(let s): return s
        }
    }
}

/// Writes 16 kHz mono 16-bit PCM WAV files, used by live capture persistence and tests.
public enum WAVWriter {
    public static func write(samples: [Float], to url: URL, sampleRate: Int = 16_000) throws {
        try write(source: PCMSource(samples: samples), to: url, sampleRate: sampleRate)
    }

    static let maximumSamples = (Int(UInt32.max) - 36) / 2

    private static func header(_ count: Int, sampleRate: Int) throws -> Data {
        var data = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        guard (0...maximumSamples).contains(count) else { throw AudioError.storage }
        let byteCount = UInt32(count * 2)
        data.append(Data("RIFF".utf8)); u32(36 + byteCount); data.append(Data("WAVE".utf8))
        data.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(byteCount)
        return data
    }

    private static let blockSize = 32_000

    private static func pcm16(_ source: PCMSource, from start: Int) throws -> [Int16] {
        let part = try source.read(start..<min(start + blockSize, source.count))
        return part.map { Int16(($0.isFinite ? max(-1, min(1, $0)) : 0) * 32767.0) }
    }

    // A previous conversion may have the expected length but damaged contents.
    // Check both the header and every PCM block before retiring the original.
    static func matches(_ url: URL, source: PCMSource) throws -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw AudioError.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let expected = try header(source.count, sampleRate: 16_000)
        guard try file.read(upToCount: expected.count) == expected else { return false }
        for start in stride(from: 0, to: source.count, by: blockSize) {
            let pcm = try pcm16(source, from: start)
            let equal = try autoreleasepool {
                let bytes = try file.read(upToCount: pcm.count * 2)
                return pcm.withUnsafeBytes { bytes?.elementsEqual($0) == true }
            }
            if !equal { return false }
        }
        return try file.read(upToCount: 1) == nil
    }

    public static func write(source: PCMSource, to url: URL, sampleRate: Int = 16_000) throws {
        let data = try header(source.count, sampleRate: sampleRate)
        // Stream large takes to a private sibling, then replace atomically.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".take-\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw AudioError.storage }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            for start in stride(from: 0, to: source.count, by: blockSize) {
                let pcm = try pcm16(source, from: start)
                try pcm.withUnsafeBytes { try file.write(contentsOf: $0) }
            }
            try file.synchronize()
            try file.close()
            guard rename(temp.path, url.path) == 0 else { throw AudioError.storage }
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: temp)
            throw AudioError.storage
        }
    }
}

// MARK: - Input devices

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public var id: String { uid }
    public var deviceID: AudioDeviceID
    public var uid: String
    public var name: String
    public var isDefault: Bool
    public init(deviceID: AudioDeviceID, uid: String, name: String, isDefault: Bool) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.isDefault = isDefault
    }
}

/// Enumerates CoreAudio input devices so Live Recording can show and switch real hardware inputs.
public enum AudioInputDevices {
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ obj: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var addr = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>? = nil
        let status = AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value)
        guard status == noErr, let v = value else { return "" }
        return v.takeRetainedValue() as String
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    public static func list() -> [AudioInputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        var defAddr = address(kAudioHardwarePropertyDefaultInputDevice)
        var defID: AudioDeviceID = 0
        var defSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(system, &defAddr, 0, nil, &defSize, &defID)
        var out: [AudioInputDevice] = []
        for id in ids where hasInput(id) {
            let uid = string(id, kAudioDevicePropertyDeviceUID)
            let name = string(id, kAudioObjectPropertyName)
            guard !uid.isEmpty, !name.isEmpty else { continue }
            out.append(AudioInputDevice(deviceID: id, uid: uid, name: name, isDefault: id == defID))
        }
        return out
    }

    public static func deviceID(forUID uid: String?) -> AudioDeviceID? {
        guard let uid = uid, !uid.isEmpty else { return nil }
        return list().first { $0.uid == uid }?.deviceID
    }

    public static func defaultInputName() -> String? {
        list().first(where: { $0.isDefault })?.name
    }
}

// MARK: - Microphone capture

/// Captures a CoreAudio input device (default or explicitly chosen), converts to 16 kHz mono float and
/// delivers small chunks on a background queue. Configuration changes, device removal and sleep are
/// reported through onError so the UI can settle the take instead of freezing.
public final class MicrophoneCapture: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let queue = DispatchQueue(label: "goftar.capture", qos: .userInitiated)
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var errorHandler: (@Sendable (String) -> Void)?
    private var isRunning = false

    public init() {}

    /// Requests microphone permission (first call shows the macOS prompt) and starts capture.
    /// Passing a device UID selects that CoreAudio input; nil uses the system default input.
    public func start(deviceUID: String? = nil, onChunk: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (String) -> Void) async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .denied || status == .restricted { throw AudioError.microphoneDenied }
        if status == .notDetermined {
            let granted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) }
            }
            if !granted { throw AudioError.microphoneDenied }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.startLocked(deviceUID: deviceUID, onChunk: onChunk, onError: onError); cont.resume() }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private func startLocked(deviceUID: String?, onChunk: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable (String) -> Void) throws {
        if isRunning { stopLocked() }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let uid = deviceUID, !uid.isEmpty {
            guard let id = AudioInputDevices.deviceID(forUID: uid) else { throw AudioError.microphoneUnavailable }
            guard let unit = input.audioUnit else { throw AudioError.microphoneUnavailable }
            var device = id
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr {
                throw AudioError.microphoneUnavailable
            }
        }
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw AudioError.microphoneUnavailable }
        guard let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw AudioError.captureFailed(tr("live.formatFailure"))
        }
        guard let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw AudioError.captureFailed(tr("live.formatFailure"))
        }
        self.converter = converter
        let ratio = inFormat.sampleRate / 16_000.0
        let conversionError = tr("live.formatFailure")
        input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { buffer, _ in
            let frames = Double(buffer.frameLength) / ratio
            let capacity = AVAudioFrameCount(max(64, frames + 64))
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
                onError(conversionError)
                return
            }
            var handed = false
            var err: NSError?
            let status = converter.convert(to: out, error: &err) { _, outStatus in
                if handed { outStatus.pointee = .noDataNow; return nil }
                handed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, err == nil, handed, let ptr = out.floatChannelData?[0] else {
                onError(conversionError)
                return
            }
            // The converter may need another input buffer before emitting its first sample.
            guard out.frameLength > 0 else { return }
            let chunk = Array(UnsafeBufferPointer(start: ptr, count: Int(out.frameLength)))
            onChunk(chunk)
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw AudioError.captureFailed(error.localizedDescription)
        }
        self.engine = engine
        self.errorHandler = onError
        isRunning = true
        installObservers(for: engine, uid: deviceUID)
    }

    private func installObservers(for engine: AVAudioEngine, uid: String?) {
        removeObservers()
        let center = NotificationCenter.default
        let sleep = NSWorkspace.shared.notificationCenter
        observers.append((center, center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self, weak engine] _ in
            self?.interrupted(tr("live.routeChanged"), engine: engine)
        }))
        observers.append((center, center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self, weak engine] note in
            guard let device = note.object as? AVCaptureDevice, device.hasMediaType(.audio),
                  uid != nil && uid == device.uniqueID else { return }
            self?.interrupted(tr("live.inputRemoved"), engine: engine)
        }))
        observers.append((sleep, sleep.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self, weak engine] _ in
            self?.interrupted(tr("live.sleep"), engine: engine)
        }))
    }

    private func interrupted(_ message: String, engine: AVAudioEngine?) {
        queue.async {
            guard self.isRunning, self.engine === engine else { return }
            self.errorHandler?(message)
        }
    }

    private func removeObservers() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    public func stop() {
        queue.async {
            self.stopLocked()
        }
    }

    private func stopLocked() {
        isRunning = false
        removeObservers()
        errorHandler = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        converter = nil
    }
}
