import AVFoundation
import CoreAudio

/// One mono 16 kHz track (the rate the speech models use). Plain PCM in CAF, so a crash mid-meeting
/// still leaves a readable file to transcribe on the next launch.
final class Track {
    private let file: AVAudioFile
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var listener: (([Float]) -> Void)?

    /// Live captions: gets each batch of 16 kHz samples, on the audio thread; nil stops it.
    func listen(_ f: (([Float]) -> Void)?) {
        lock.lock()
        listener = f
        lock.unlock()
    }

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
        listener?(Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))))
    }
}

/// The recording device's sample rate, read on the audio thread and updated when the device changes it.
// ponytail: a plain Double shared across threads (aligned 64-bit, so reads aren't torn); a lock if it ever grows.
private final class Rate { var value = 48000.0 }

/// Records the mic (you) and everything the Mac plays (the others on the call) into two tracks.
/// System audio comes from a Core Audio process tap: no screen recording permission, no bot in the call.
final class Recorder {
    /// Recordings start and stop here, never on the main thread: opening a Bluetooth headset's mic already in a call
    /// blocks for 3 s (AVAudioEngine waits for a format change that never comes), which froze the popup.
    static let queue = DispatchQueue(label: "cryo.recorder", qos: .userInitiated)
    private static var current: Recorder? // only touched on `queue`
    /// Shorter recordings are a misclick: dropped, not transcribed (an empty one can't be).
    static let shortest = 2.0

    /// Starts recording into `dir` on the recorder queue; `done` gets the error, if any, on the main queue.
    static func start(into dir: URL, systemAudio: Bool, done: @escaping (Error?) -> Void) {
        queue.async {
            do {
                current = try Recorder(into: dir, systemAudio: systemAudio)
                DispatchQueue.main.async { done(nil) }
            } catch {
                try? FileManager.default.removeItem(at: dir)
                DispatchQueue.main.async { done(error) }
            }
        }
    }

    /// Stops the recording (after its start, if that's still going) and finishes its files. `done`, on the main queue,
    /// gets whether it's worth transcribing; a misclick's folder is deleted.
    static func stop(_ dir: URL, done: @escaping (Bool) -> Void) {
        queue.async {
            current?.stop()
            current = nil
            let keep = Recorder.keep(dir)
            DispatchQueue.main.async { done(keep) }
        }
    }

    /// Live captions for the current recording: each track's samples as they're recorded (after its start, if that's
    /// still going). A track that isn't recorded never calls.
    static func listen(mic: @escaping ([Float]) -> Void, call: @escaping ([Float]) -> Void) {
        queue.async {
            current?.mic?.listen(mic)
            current?.call?.listen(call)
        }
    }

    /// At quit: waits for the files to be finished.
    static func stopNow() {
        queue.sync {
            current?.stop()
            current = nil
        }
    }

    /// Long enough to transcribe; a shorter recording's folder is deleted.
    static func keep(_ dir: URL) -> Bool {
        let tracks = ["mic.caf", "call.caf"].map { Transcriber.length(dir.appendingPathComponent($0)) }
        if tracks.max() ?? 0 >= shortest { return true }
        try? FileManager.default.removeItem(at: dir)
        return false
    }

    private let engine = AVAudioEngine()
    private var mic: Track?
    private var call: Track?
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var observer: Any?

    init(into dir: URL, systemAudio: Bool, mic useMic: Bool = true) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if useMic { mic = try Track(dir.appendingPathComponent("mic.caf")) }
        if systemAudio { call = try Track(dir.appendingPathComponent("call.caf")) }
        do {
            // The mic first: a Bluetooth headset's mic switches it to its hands-free mode, which changes its rate; the
            // system audio capture runs on the same device, so it should start after that switch, not before.
            if useMic { try startMic() }
            if systemAudio { try startCall() }
        } catch {
            stop()
            throw error
        }
    }

    /// The fallback way to ask: macOS only lists Cryo under System Audio Recording once Cryo has asked, which happens when the capture starts.
    /// So this starts it for a moment (no mic, nothing kept) to bring up macOS's own prompt.
    static func askForSystemAudio() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cryo-ask-\(UUID().uuidString)")
        guard let probe = try? Recorder(into: dir, systemAudio: true, mic: false) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            probe.stop()
            try? FileManager.default.removeItem(at: dir)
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
        // On the recorder queue, since switching to a Bluetooth mic can block for seconds.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            Recorder.queue.async { [weak self] in
                guard let self, mic != nil else { return }
                engine.inputNode.removeTap(onBus: 0)
                Mic.use(in: engine)
                installMicTap()
                try? engine.start()
            }
        }
        try engine.start()
    }

    private func installMicTap() {
        let input = engine.inputNode
        // The hardware's format, not the node's output format: right after a device switch (a Bluetooth headset going
        // into or out of hands-free mode) the output format is still the old rate, and a tap at that rate throws and kills the app.
        let format = input.inputFormat(forBus: 0)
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

        // Audio arrives at the recording device's own rate, which isn't the tap's and can change mid-meeting (a Bluetooth
        // headset switching modes). Read it now and follow changes; a wrong rate plays the others back too fast or slow.
        let rate = Rate()
        var nominal = 0.0
        try check(Mic.get(aggregate, kAudioDevicePropertyNominalSampleRate, &nominal), "read the recording rate")
        rate.value = nominal
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(aggregate, &address, nil) { [aggregate] _, _ in
            var now = 0.0
            if Mic.get(aggregate, kAudioDevicePropertyNominalSampleRate, &now) == noErr, now > 0 { rate.value = now }
        }

        // The tap's stream comes after any input streams of the output device itself (e.g. a headset mic), so take the last.
        // ponytail: writes on the audio thread; move to a ring buffer if glitches show up on slow disks.
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, nil) { [weak self] _, input, _, _, _ in
            guard let tap = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).last,
                  let data = tap.mData else { return }
            self?.call?.append(data.assumingMemoryBound(to: Float.self), count: Int(tap.mDataByteSize) / 4, rate: rate.value)
        }, "start recording system audio")
        try check(AudioDeviceStart(aggregate, proc), "start recording system audio")
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status == noErr else { throw Failure("Couldn't \(what) (error \(status)).") }
    }
}

/// System Audio Recording has no public status API. macOS's own permission functions (TCC), which the reference apps
/// for Core Audio taps use too, report and request it; if they're ever missing, Cryo starts the capture briefly instead.
// ponytail: private TCC functions, looked up at run time; the fallback keeps Cryo working if a macOS update drops them.
enum SystemAudioAccess {
    enum Status { case allowed, denied, notAsked }
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture" as CFString

    /// nil when macOS can't say (the functions are missing).
    static var status: Status? {
        guard let f = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        switch unsafeBitCast(f, to: (@convention(c) (CFString, CFDictionary?) -> Int).self)(service, nil) {
        case 0: return .allowed
        case 1: return .denied
        default: return .notAsked
        }
    }

    /// Brings up macOS's prompt; `done` runs on the main queue once it's answered.
    static func request(_ done: @escaping (Bool) -> Void) {
        guard let f = dlsym(tcc, "TCCAccessRequest") else {
            Recorder.askForSystemAudio()
            return DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done(status == .allowed) }
        }
        typealias Request = @convention(c) (CFString, CFDictionary?, @convention(block) @escaping (Bool) -> Void) -> Void
        unsafeBitCast(f, to: Request.self)(service, nil) { granted in DispatchQueue.main.async { done(granted) } }
    }
}
