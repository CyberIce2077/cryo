import AVFoundation
import FluidAudio

/// Turns a finished recording into `~/Meetings/<name>.md` and `<name>.m4a`, then deletes the raw tracks.
/// An imported file (`source`) becomes a single call track first. Models are loaded per job and released after,
/// so Cryo stays small while idle.
enum Transcriber {
    static func run(_ name: String, source: URL? = nil, status: @escaping @Sendable (String) -> Void) async throws {
        let dir = Meetings.pending.appendingPathComponent(name)
        let deleteAudio = source.map(Meetings.deletesAudio) ?? false // import_file's delete_audio
        if let source {
            status("Reading \(source.lastPathComponent)…")
            try await extract(source, into: dir)
        }
        let mic = dir.appendingPathComponent("mic.caf"), call = dir.appendingPathComponent("call.caf")
        let seconds = max(length(mic), length(call))

        status("Loading the speech model…")
        // The model is downloaded once (first run); after that FluidAudio only reports loading it from disk.
        let models = try await AsrModels.downloadAndLoad(version: .ultra) { p in
            if case .downloading(_, let files) = p.phase, files > 0 {
                status(String(format: "Downloading the speech model (first time only)… %.0f%%", p.fractionCompleted * 100))
            }
        }
        let asr = AsrManager(config: .default)
        try await asr.loadModels(models)
        let boost = await vocabulary(Meetings.vocabulary, status: status)
        func words(_ url: URL) async throws -> [Word] {
            guard length(url) >= 1 else { return [] } // nothing recorded on this track
            var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
            let result = try await asr.transcribe(url, decoderState: &state)
            let timings = result.tokenTimings ?? []
            let words = buildWordTimings(from: timings).map { Word(text: $0.word, start: $0.startTime, end: $0.endTime) }
            // Holds the whole track in memory (about 230 MB an hour) for the vocabulary pass; stream it if that ever matters.
            guard let boost, let samples = try? AudioConverter().resampleAudioFile(url),
                  let out = await boost.rescore(text: result.text, tokenTimings: timings, audioSamples: samples) else { return words }
            return Transcript.replace(words, out.replacements.compactMap { r in
                guard r.shouldReplace, let range = r.wordRange, let text = r.replacementWord else { return nil }
                return (range, text)
            })
        }
        status("Transcribing…")
        let me = try await words(mic)
        let others = try await words(call)

        var segments: [Segment] = []
        if !others.isEmpty {
            status("Telling speakers apart…")
            let diarizer = OfflineDiarizerManager()
            try await diarizer.prepareModels()
            segments = try await diarizer.process(call).segments.map {
                Segment(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
            }
        }

        status("Saving…")
        let folder = Meetings.folder // read once, so audio and transcript land together even if Settings changes it now
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if Meetings.all(in: folder).first(where: { $0.name == name })?.audio == nil { // never replace a file that was dropped in
            try mix([mic, call], to: folder.appendingPathComponent(name + ".m4a"))
        }
        let turns = Transcript.turns(me: me, others: others, segments: segments)
        let md = Transcript.markdown(title: "Meeting " + Meetings.title(name), duration: seconds, turns: turns)
        try md.write(to: folder.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        if deleteAudio, let source { try? FileManager.default.removeItem(at: source) } // asked for: only the transcript stays
        try FileManager.default.removeItem(at: dir)
    }

    /// Settings' names and terms: a small extra model (about 100 MB, downloaded once) listens for them, and a misheard
    /// word becomes the term only when it's spelled alike and the audio agrees. Strict on purpose, so it fixes some
    /// misspellings and rarely adds wrong words: with FluidAudio's defaults (made for recall), "sure sure" became a client's
    /// name in a real meeting, and its acoustic rescue (on for lists of up to 10 terms) turned "electric" into "Valeria"
    /// in a real call. Without the model (offline on first use), the meeting is transcribed as usual.
    static func vocabulary(_ terms: [String], status: @escaping @Sendable (String) -> Void) async -> VocabularyBoostingSession? {
        guard !terms.isEmpty else { return nil }
        guard let ctc = try? await CtcModels.downloadAndLoad(variant: .ctc110m, progressHandler: { p in
            if case .downloading(_, let files) = p.phase, files > 0 {
                status(String(format: "Downloading the names and terms model (first time only)… %.0f%%", p.fractionCompleted * 100))
            }
        }) else { return nil }
        return try? await VocabularyBoostingSession(vocabulary: CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) }),
                                                    ctcModels: ctc, config: VocabularyRescorer.Config(spotterRescueEnabled: false),
                                                    thresholds: .init(cbw: 0, minSimilarity: 0.7))
    }

    /// The audio of any file AVFoundation reads (audio or video), as a 16 kHz mono call track. Written next door and
    /// moved in when complete, so a half-read file never looks like a recording waiting for transcription.
    static func extract(_ source: URL, into dir: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure("\(source.lastPathComponent) has no audio.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        reader.startReading()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var out: Track? = try Track(temp.appendingPathComponent("call.caf"))
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 4, destination: &samples)
            out?.append(samples, count: samples.count, rate: 16000)
        }
        out = nil // closes the file
        guard reader.status == .completed else {
            throw Failure("Couldn't read \(source.lastPathComponent): \(reader.error?.localizedDescription ?? "unknown error").")
        }
        try FileManager.default.createDirectory(at: Meetings.pending, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.moveItem(at: temp, to: dir)
    }

    static func length(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// Both tracks summed into one mono AAC file to listen back to (about 15 MB an hour).
    static func mix(_ tracks: [URL], to url: URL) throws {
        let files = tracks.compactMap { try? AVAudioFile(forReading: $0) }
        guard let format = files.first?.processingFormat else { return }
        let out = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk: AVAudioFrameCount = 16000 * 10
        let sum = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
        let part = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)!
        while true {
            sum.frameLength = 0
            for f in files {
                part.frameLength = 0
                try? f.read(into: part, frameCount: chunk)
                if part.frameLength > sum.frameLength {
                    // Zero the new tail before adding into it.
                    (sum.floatChannelData![0] + Int(sum.frameLength)).update(repeating: 0, count: Int(part.frameLength - sum.frameLength))
                    sum.frameLength = part.frameLength
                }
                for i in 0..<Int(part.frameLength) { sum.floatChannelData![0][i] += part.floatChannelData![0][i] }
            }
            guard sum.frameLength > 0 else { break }
            for i in 0..<Int(sum.frameLength) { sum.floatChannelData![0][i] = min(max(sum.floatChannelData![0][i], -1), 1) }
            try out.write(from: sum)
        }
    }
}
