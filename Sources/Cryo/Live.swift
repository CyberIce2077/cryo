import AVFoundation
import FluidAudio

/// Live captions for the recording in progress: a streaming model per track (the mic as Me, system audio as Them), fed
/// by the recorder, about two seconds behind the speaker. Only for watching: the saved transcript still comes from the
/// full pass after Stop, with speakers told apart. The models load on start and are released when it's over.
final class Live {
    /// The text so far, and a status line while the model loads or if it fails; on the main queue.
    var onChange: (LiveText, String?) -> Void = { _, _ in }
    private let mic: Feed
    private let call: Feed?
    private let begin = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private var stopping = false

    init(systemAudio: Bool) {
        mic = Feed(begin: begin)
        call = systemAudio ? Feed(begin: begin) : nil
        Recorder.listen(mic: mic.add, call: call?.add ?? { _ in })
        Task.detached(priority: .userInitiated) { [self] in await run() }
    }

    /// The recording stopped: the rest is decoded, then the models are released.
    func stop() {
        lock.lock()
        stopping = true
        lock.unlock()
    }

    private var isStopping: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopping
    }

    private func post(_ text: LiveText, _ status: String?) {
        DispatchQueue.main.async { [self] in onChange(text, status) }
    }

    private func run() async {
        var text = LiveText(call: call != nil)
        let feeds = [mic, call].compactMap { $0 }
        do {
            post(text, "Loading the live speech model…")
            // One after the other: the first downloads the model (first time only), the second finds it on disk.
            for feed in feeds {
                try await feed.asr.loadModels(progressHandler: { [self] p in
                    if case .downloading(_, let files) = p.phase, files > 0 {
                        post(LiveText(call: false), String(format: "Downloading the live speech model (first time only)… %.0f%%", p.fractionCompleted * 100))
                    }
                })
            }
            post(text, nil)
            var shown = 0
            while true {
                let last = isStopping // decode what's there, then stop
                text.add(mic: try await mic.decode(final: last), heardUntil: mic.end - 2.1)
                if let call {
                    let words = try await call.decode(final: last)
                    // Decoded up to about two seconds before the newest audio; if system audio stalls, the clock moves it on.
                    text.add(call: words, heardUntil: max(call.end - 2.1, ProcessInfo.processInfo.systemUptime - begin - 6))
                }
                if last { text.finish() }
                let count = text.me.count + text.others.count
                if count != shown || last { post(text, nil) }
                shown = count
                if last { break }
                try await Task.sleep(for: .milliseconds(400))
            }
        } catch {
            post(text, "Live transcript stopped: \(error.localizedDescription)")
        }
        Recorder.listen(mic: { _ in }, call: { _ in }) // after a failure: no more samples piling up
        for feed in feeds { await feed.asr.cleanup() }
    }
}

/// One track's samples on their way to its model.
private final class Feed {
    let asr = StreamingUnifiedAsrManager()
    private let begin: Double
    private let lock = NSLock()
    private var samples: [Float] = []
    private var first: Double? // seconds into the session of this track's first sample
    private var fed = 0 // samples handed to the model; only the decoding loop touches it
    private let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!

    init(begin: Double) { self.begin = begin }

    /// From the audio thread.
    func add(_ s: [Float]) {
        lock.lock()
        if first == nil { first = ProcessInfo.processInfo.systemUptime - begin - Double(s.count) / 16000 }
        samples += s
        lock.unlock()
    }

    private func take() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let new = samples
        samples = []
        return new
    }

    private var offset: Double {
        lock.lock()
        defer { lock.unlock() }
        return first ?? 0
    }

    /// Seconds into the session of the newest audio given to the model.
    var end: Double { offset + Double(fed) / 16000 }

    /// Hands the new samples to the model and returns the tokens it decoded, timed from the start of the session.
    func decode(final: Bool) async throws -> [Word] {
        let new = take()
        if !new.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(new.count)) {
            buffer.frameLength = AVAudioFrameCount(new.count)
            buffer.floatChannelData![0].update(from: new, count: new.count)
            try await asr.appendAudio(buffer)
            fed += new.count
        }
        if final { _ = try await asr.finish() } else { try await asr.processBufferedAudio() }
        let offset = offset
        return await asr.consumeTokenTimings().map { Word(text: $0.token, start: $0.startTime + offset, end: $0.endTime + offset) }
    }
}
