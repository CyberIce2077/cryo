import AVFoundation
import CoreAudio

/// One mono 16 kHz track (the rate the speech models use). Plain PCM in CAF, so a crash mid-meeting
/// still leaves a readable file to transcribe on the next launch.
final class Track {
    private let file: AVAudioFile
    private var converter: AVAudioConverter?
    private let lock = NSLock()

    init(_ url: URL) throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    /// Mono float samples at any rate; resampled on the way in.
    func append(_ samples: UnsafePointer<Float>, count: Int, rate: Double) {
        guard count > 0, let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        buffer.floatChannelData![0].update(from: samples, count: count)
        lock.lock()
        defer { lock.unlock() }
        if converter?.inputFormat.sampleRate != rate { converter = AVAudioConverter(from: input, to: file.processingFormat) }
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                        frameCapacity: AVAudioFrameCount(Double(count) * 16000 / rate) + 64) else { return }
        var fed = false
        converter.convert(to: out, error: nil) { _, status in
            status.pointee = fed ? .noDataNow : .haveData
            defer { fed = true }
            return fed ? nil : buffer
        }
        try? file.write(from: out)
    }
}

/// Records the mic (you) and everything the Mac plays (the others on the call) into two tracks.
/// System audio comes from a Core Audio process tap: no screen recording permission, no bot in the call.
final class Recorder {
    private let engine = AVAudioEngine()
    private var mic: Track?
    private var call: Track?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var observer: Any?

    init(into dir: URL, systemAudio: Bool) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        mic = try Track(dir.appendingPathComponent("mic.caf"))
        if systemAudio { call = try Track(dir.appendingPathComponent("call.caf")) }
        do {
            if systemAudio { try startCall() }
            try startMic()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        proc = nil
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        mic = nil // closing the files writes their final headers
        call = nil
    }

    // MARK: Mic

    private func startMic() throws {
        Mic.use(in: engine)
        installMicTap()
        // Plugging in headphones or switching mics stops the engine; pick the new device up and keep going.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, mic != nil else { return }
            engine.inputNode.removeTap(onBus: 0)
            Mic.use(in: engine)
            installMicTap()
            try? engine.start()
        }
        try engine.start()
    }

    private func installMicTap() {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            // The first channel is the mic itself; multichannel interfaces add more.
            guard let data = buffer.floatChannelData else { return }
            self?.mic?.append(data[0], count: Int(buffer.frameLength), rate: format.sampleRate)
        }
    }

    // MARK: Call audio

    private func startCall() throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tap), "create the system audio tap")

        var format = AudioStreamBasicDescription()
        try check(Mic.get(tap, kAudioTapPropertyFormat, &format), "read the system audio format")
        let rate = format.mSampleRate

        // The aggregate device runs on the output device's clock and carries the tap as its input.
        var output = AudioObjectID(kAudioObjectUnknown)
        try check(Mic.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &output), "find the output device")
        var uid: Unmanaged<CFString>?
        try check(Mic.get(output, kAudioDevicePropertyDeviceUID, &uid), "read the output device")
        let outputUID = uid!.takeRetainedValue() as String
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Cryo",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate), "create the recording device")

        // The tap's stream comes after any input streams of the output device itself (e.g. a headset mic), so take the last.
        // ponytail: writes on the audio thread; move to a ring buffer if glitches show up on slow disks.
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { [weak self] _, input, _, _, _ in
            guard let tap = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last,
                  let data = tap.mData else { return }
            self?.call?.append(data.assumingMemoryBound(to: Float.self), count: Int(tap.mDataByteSize) / 4, rate: rate)
        }, "start recording system audio")
        try check(AudioDeviceStart(aggregate, proc), "start recording system audio")
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw Failure("Couldn't \(what) (error \(status)).") }
    }
}
