// Core Audio capture adapter.
import Foundation
import AVFoundation
import CoreAudio
import Darwin

enum ProbeError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
func checked(_ status: OSStatus, _ operation: String) throws {
    if status != noErr { throw ProbeError.message("\(operation): OSStatus \(status)") }
}

// AVAudioEngine may deliver more frames than its requested bufferSize.
// Split without allocation and retain the host timestamp for each sub-block.
func enqueue(_ track: Track, _ samples: UnsafePointer<Float>, frames: UInt32,
             stride: UInt32, rate: Double, host: UInt64, ticksPerFrame: Double) {
    var offset: UInt32 = 0
    while offset < frames {
        let count = min(4096, frames - offset)
        let timestamp = host == 0 ? 0 : host + UInt64(Double(offset) * ticksPerFrame)
        _ = tx_probe_push(track.queue, samples.advanced(by: Int(offset * stride)),
            count, stride, rate, timestamp)
        offset += count
    }
}

// Diagnostic only: channel zero, float32 PCM, one SPSC queue per source.
final class Track: @unchecked Sendable {
    // Float32 mono. RIFF counts 36 header bytes in its UInt32 chunk size.
    static let maxWaveFrames = (UInt64(UInt32.max) - 36) / 4
    static func fitsWave(_ frames: UInt64, adding count: UInt32) -> Bool {
        frames <= maxWaveFrames && UInt64(count) <= maxWaveFrames - frames
    }
    let queue: OpaquePointer = tx_probe_queue_new()!
    let name: String
    private var file: FileHandle?
    private let url: URL
    private var buffer = [Float](repeating: 0, count: 4096)
    private(set) var frames: UInt64 = 0
    private(set) var blocks: UInt64 = 0
    private(set) var nonzeroBlocks: UInt64 = 0
    private(set) var peak: Float = 0
    private(set) var sampleRate: Double = 0
    private var firstHost: UInt64?
    private var lastHost: UInt64 = 0
    private var sumSquares: Double = 0
    private(set) var issue: String?
    var meter = AudioMeter() // Access only on the serial consumer, like frames.
    let maximumSeconds: Double?
    var reachedLimit: Bool { maximumSeconds.map { sampleRate > 0 && Double(frames) >= $0 * sampleRate } ?? false }

    init(_ name: String, directory: URL, maximumSeconds: Double? = nil) throws {
        self.name = name
        self.maximumSeconds = maximumSeconds
        url = directory.appendingPathComponent("\(name).wav")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0, count: 44)) else {
            throw ProbeError.message("Não foi possível criar \(url.lastPathComponent)")
        }
        file = try FileHandle(forWritingTo: url)
        try file?.seekToEnd()
    }
    deinit { tx_probe_queue_free(queue); try? file?.close() }

    func drain() {
        var info = BlockInfo()
        while tx_probe_pop(queue, &buffer, 4096, &info) {
            if sampleRate == 0 { sampleRate = info.sample_rate }
            if sampleRate != info.sample_rate { issue = "Taxa mudou durante o teste"; continue }
            if let maximumSeconds {
                let remaining = max(0, Int(maximumSeconds * sampleRate) - Int(frames))
                if remaining == 0 { continue } // Explicit end of bounded diagnostic input.
                if remaining < Int(info.frames) {
                    info.frames = UInt32(remaining)
                    info.peak = buffer.prefix(remaining).map { abs($0) }.max() ?? 0
                    info.rms = sqrt(buffer.prefix(remaining).reduce(Float(0)) { $0 + $1 * $1 } / Float(remaining))
                }
            }
            // Keep the last valid file repairable, including during teardown.
            guard Self.fitsWave(frames, adding: info.frames) else {
                issue = "Limite do arquivo WAV atingido. Áudio preservado. Inicie outra sessão."
                continue
            }
            firstHost = firstHost ?? info.host_time
            lastHost = info.host_time
            frames += UInt64(info.frames); blocks += 1
            if info.peak > 0.00001 { nonzeroBlocks += 1 }
            peak = max(peak, info.peak)
            sumSquares += Double(info.rms * info.rms) * Double(info.frames)
            meter.receive(rms: info.rms, peak: info.peak, frames: info.frames,
                          now: ProcessInfo.processInfo.systemUptime)
            do {
                try buffer.withUnsafeBytes { bytes in
                    try file?.write(contentsOf: bytes.prefix(Int(info.frames) * 4))
                }
            } catch { issue = error.localizedDescription }
        }
    }
    private func waveHeader(count: UInt64? = nil) -> Data {
        var header = Data()
        func ascii(_ s: String) { header.append(s.data(using: .ascii)!) }
        func u16(_ n: UInt16) { var x = n.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        func u32(_ n: UInt32) { var x = n.littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        let size = UInt32((count ?? frames) * 4)
        ascii("RIFF"); u32(36 + size); ascii("WAVEfmt "); u32(16)
        u16(3); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate) * 4)
        u16(4); u16(32); ascii("data"); u32(size)
        return header
    }
    // Called only by the same serial consumer as drain/finish. The snapshot is
    // immutable while inference reads it; capture continues into the source WAV.
    func snapshot(to destination: URL) throws {
        try snapshot(from: 0, through: frames, to: destination)
    }
    func snapshot(from start: UInt64, through end: UInt64, to destination: URL) throws {
        guard start < end, end <= frames, Double(end - start) <= sampleRate * 60 else {
            throw ProbeError.message("Intervalo de áudio inválido")
        }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        try reader.seek(toOffset: 44 + start * 4)
        let count = Int((end - start) * 4)
        guard let data = try reader.read(upToCount: count), data.count == count else {
            throw ProbeError.message("Áudio incompleto em disco")
        }
        var output = waveHeader(count: end - start); output.append(data)
        try output.write(to: destination, options: .atomic)
    }
    func checkpoint() throws {
        guard frames > 0, let file else { return }
        try file.seek(toOffset: 0); try file.write(contentsOf: waveHeader())
        try file.seekToEnd(); try file.synchronize()
    }
    func finish() -> [String: Any] {
        drain()
        let header = waveHeader()
        do { try file?.seek(toOffset: 0); try file?.write(contentsOf: header); try file?.close(); file = nil }
        catch { issue = error.localizedDescription }
        return ["source": name, "frames": frames, "sampleRate": sampleRate,
            "durationSeconds": sampleRate > 0 ? Double(frames) / sampleRate : 0,
            "blocks": blocks, "nonzeroBlocks": nonzeroBlocks, "peak": peak,
            "rms": frames > 0 ? sqrt(sumSquares / Double(frames)) : 0,
            "droppedBlocks": tx_probe_dropped(queue), "firstHostTime": firstHost ?? 0,
            "lastHostTime": lastHost, "error": issue as Any? ?? NSNull(),
            "audioFile": url.lastPathComponent]
    }
}

final class SystemCapture {
#if SYSTEM_AUDIO_HARDWARE_TEST
    var testExcludedProcesses: [AudioObjectID] = []
    private var suppressTestDelivery = false
    func suppressCallbacksForTest() { router.queue.sync { suppressTestDelivery = true } }
#endif
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    let router: SystemTapRouter
    let streamID: Int
    private(set) var rate: Double = 0
    init(router: SystemTapRouter = SystemTapRouter(), streamID: Int = 0) {
        self.router = router; self.streamID = streamID
    }
    private var started = false
    private var cancellation: CaptureCancellation?

    func prepare(track: Track, cancellation: CaptureCancellation) throws {
        self.cancellation = cancellation
        try cancellation.check()
#if SYSTEM_AUDIO_HARDWARE_TEST
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: testExcludedProcesses)
#else
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
#endif
        description.name = "Transcriball — captura local"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        cancellation.mark("system-create-tap")
        try checked(AudioHardwareCreateProcessTap(description, &tap), "Criar tap")
        do {
            try cancellation.check()
            var format = AudioStreamBasicDescription()
            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            cancellation.mark("system-tap-format")
            try checked(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format), "Formato do tap")
            guard format.mFormatID == kAudioFormatLinearPCM,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32 else { throw ProbeError.message("Formato do tap não é float32 PCM") }
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Transcriball (privado)",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true]]]
            cancellation.mark("system-create-aggregate")
            try checked(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate), "Criar agregado")
            try cancellation.check()
            let rate = format.mSampleRate
            self.rate = rate
            let router = self.router, streamID = self.streamID
            let ticksPerFrame = Double(AVAudioTime.hostTime(forSeconds: 1)) / rate
            cancellation.mark("system-create-callback")
            try checked(AudioDeviceCreateIOProcIDWithBlock(&io, aggregate, router.queue) {
                _, input, inputTime, _, _ in
                guard !cancellation.isCancelled else { return }
#if SYSTEM_AUDIO_HARDWARE_TEST
                if self.suppressTestDelivery { return }
#endif
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let first = buffers.first, let data = first.mData, first.mNumberChannels > 0 else { return }
                let frames = first.mDataByteSize / 4 / first.mNumberChannels
                router.receive(streamID, track: track, data.assumingMemoryBound(to: Float.self), frames: frames,
                    stride: first.mNumberChannels, rate: rate, host: inputTime.pointee.mHostTime,
                    ticksPerFrame: ticksPerFrame)
            }, "Criar callback")
            try cancellation.check()
        } catch { stop(); throw error }
    }
    func activate() throws {
        try cancellation?.check()
        cancellation?.mark("system-start")
        try checked(AudioDeviceStart(aggregate, io), "Iniciar captura do sistema")
        started = true
        try cancellation?.check()
    }
    func stop() {
        if aggregate != 0, let io {
            if started { AudioDeviceStop(aggregate, io) }
            AudioDeviceDestroyIOProcID(aggregate, io)
        }
        // Make sure no queued callback still owns/uses the track before teardown.
        router.queue.sync {}
        io = nil; started = false
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }
    deinit { stop() }
}
