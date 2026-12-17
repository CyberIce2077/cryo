import FluidAudio
import Foundation

/// Live transcript of the recording in progress, from when the Live tab was picked for it. Each track is cut into phrases at pauses
/// and each phrase transcribed with the same Parakeet model as the full pass; call phrases go through a small diarizer
/// that remembers voices across phrases, so the call splits into Speaker 1, 2… Saved as it grows to
/// `Meetings.live(name)` for the Meetings window's Live tab and MCP, and kept after Stop next to the full transcript.
/// The models load on start and are released when it's over.
final class Live {
    let name: String
    private let mic: Feed
    private let call: Feed?
    private let begin: Double // system uptime when the recording started: times match the full transcript's
    private let lock = NSLock()
    private var stopping = false, discarded = false

    init(name: String, systemAudio: Bool, begin: Double) {
        self.name = name
        self.begin = begin
        mic = Feed(begin: begin)
        call = systemAudio ? Feed(begin: begin) : nil
        Recorder.listen(mic: mic.add, call: call?.add ?? { _ in })
        Task.detached(priority: .userInitiated) { [self] in await run() }
    }

    /// The recording stopped: the last phrases are transcribed, then the models are released.
    func stop() { locked { stopping = true } }

    /// The recording was dropped (a misclick): so is its live transcript.
    func discard() {
        locked { stopping = true; discarded = true }
        try? FileManager.default.removeItem(at: Meetings.live(name))
        post()
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f()
    }

    private func post() {
        DispatchQueue.main.async { [name] in NotificationCenter.default.post(name: Meetings.liveChanged, object: name) }
    }

    private func save(_ text: LiveText, _ status: String? = nil) {
        guard !locked({ discarded }) else { return }
        let md = text.markdown(title: "Meeting " + Meetings.title(name), duration: ProcessInfo.processInfo.systemUptime - begin, status: status)
        try? FileManager.default.createDirectory(at: Meetings.liveFolder, withIntermediateDirectories: true)
        try? md.write(to: Meetings.live(name), atomically: true, encoding: .utf8)
        post()
    }

    private func run() async {
        var text = LiveText(call: call != nil)
        var asr: AsrManager?
        var diarizer: DiarizerManager?
        do {
            save(text, "Loading the speech model…")
            // On disk already from the full pass; downloaded once if not.
            let models = try await AsrModels.downloadAndLoad(version: .ultra)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            asr = manager
            if call != nil {
                save(text, "Loading the speaker model…")
                let d = DiarizerManager()
                d.initialize(models: try await DiarizerModels.download())
                // Phrase to phrase, the default (0.84) took every voice for one: two voices measured 0.36–0.6 apart,
                // the same voice under 0.15.
                d.speakerManager.speakerThreshold = 0.3
                d.speakerManager.embeddingThreshold = 0.2
                diarizer = d
            }
            save(text)
            while true {
                let last = locked { stopping }
                var changed = false
                for phrase in mic.phrases(final: last) {
                    text.add(mic: try await words(phrase, manager))
                    changed = true
                }
                if let call {
                    var words: [Word] = [], segments: [Segment] = []
                    for phrase in call.phrases(final: last) {
                        words += try await self.words(phrase, manager)
                        // Its voice compared with the ones heard so far; too short to tell, it goes to the nearest one.
                        let r = try? diarizer?.performCompleteDiarization(phrase.samples, atTime: phrase.start)
                        segments += (r?.segments ?? []).map {
                            Segment(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
                        }
                    }
                    // Transcribed up to its unfinished phrase; if system audio stalls, the clock moves it on.
                    let heard = max(call.heard, ProcessInfo.processInfo.systemUptime - begin - 15)
                    let shown = text.shownMine
                    text.add(call: words, segments: segments, heardUntil: heard)
                    changed = changed || !words.isEmpty || text.shownMine != shown
                }
                if last {
                    text.finish()
                    text.isEmpty ? discardEmpty() : save(text)
                    break
                }
                if changed { save(text) }
                try await Task.sleep(for: .milliseconds(300))
            }
        } catch {
            save(text, "The live transcript stopped: \(error.localizedDescription)")
        }
        Recorder.listen(mic: { _ in }, call: { _ in }) // after a failure: no more samples piling up
        await asr?.cleanup()
        diarizer?.cleanup()
    }

    /// Nobody spoke: no Live tab.
    private func discardEmpty() {
        try? FileManager.default.removeItem(at: Meetings.live(name))
        post()
    }

    /// A phrase's words, timed from the start of the session.
    private func words(_ phrase: (start: Double, samples: [Float]), _ asr: AsrManager) async throws -> [Word] {
        var samples = phrase.samples
        if samples.count < 16000 { samples += [Float](repeating: 0, count: 16000 - samples.count) } // the model's minimum
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples, decoderState: &state)
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            Word(text: $0.word, start: $0.startTime + phrase.start, end: $0.endTime + phrase.start)
        }
    }
}

/// One track's samples, from the audio thread to its phrase cutter.
private final class Feed {
    private let begin: Double
    private let lock = NSLock()
    private var samples: [Float] = []
    private var cutter: Phrases?
    private var first: Double? // seconds into the session of this track's first sample

    init(begin: Double) { self.begin = begin }

    /// From the audio thread.
    func add(_ s: [Float]) {
        lock.lock()
        if first == nil { first = ProcessInfo.processInfo.systemUptime - begin - Double(s.count) / Phrases.rate }
        samples += s
        lock.unlock()
    }

    /// The phrases that ended since last time; all of it at the end.
    func phrases(final: Bool) -> [(start: Double, samples: [Float])] {
        lock.lock()
        let new = samples, first = first
        samples = []
        lock.unlock()
        guard let first else { return [] }
        if cutter == nil { cutter = Phrases(start: first) }
        var out = cutter!.add(new)
        if final { out += cutter!.flush() }
        return out
    }

    /// Seconds into the session up to which every phrase was handed out.
    var heard: Double { cutter?.start ?? 0 }
}
