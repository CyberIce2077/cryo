import AVFoundation
import FluidAudio

/// Turns a finished recording into `~/Meetings/<name>.md` and `<name>.m4a` (mic and call as separate tracks), then
/// deletes the raw tracks. A file (`source`) is taken apart into tracks first: a single call track, or for a Cryo
/// recording transcribed again, its mic and call tracks. Models are loaded per job and released after,
/// so Cryo stays small while idle.
enum Transcriber {
    static func run(_ name: String, source: URL? = nil, status: @escaping @Sendable (String) -> Void) async throws {
        let dir = Meetings.pending.appendingPathComponent(name)
        let deleteAudio = source.map(Meetings.deletesAudio) ?? false // import_file's delete_audio
        if let source {
            status("Reading \(source.lastPathComponent)…")
            try await extract(source, into: dir, split: Meetings.isRecording(name))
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
        func words(_ url: URL) async throws -> [Word] {
            guard length(url) >= 1 else { return [] } // nothing recorded on this track
            var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
            let result = try await asr.transcribe(url, decoderState: &state)
            return buildWordTimings(from: result.tokenTimings ?? []).map { Word(text: $0.word, start: $0.startTime, end: $0.endTime) }
        }
        status("Transcribing…")
        let me = try await words(mic)
        let others = try await words(call)

        var segments: [Segment] = []
        if !others.isEmpty {
            status("Telling speakers apart…")
            let diarizer = OfflineDiarizerManager()
            try await diarizer.prepareModels()
            do {
                segments = try await diarizer.process(call).segments.map {
                    Segment(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
                }
            } catch OfflineDiarizationError.noSpeechDetected {
                // Too little call audio to tell voices apart (a few seconds): keep the words, all as one speaker.
            }
        }

        status("Saving…")
        let folder = Meetings.folder // read once, so audio and transcript land together even if Settings changes it now
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if Meetings.all(in: folder).first(where: { $0.name == name })?.audio == nil { // never replace a file that was dropped in
            try await save([mic, call], to: folder.appendingPathComponent(name + ".m4a"))
        }
        let turns = Transcript.turns(me: me, others: others, segments: segments)
        let md = Transcript.markdown(title: "Meeting " + Meetings.title(name), duration: seconds, turns: turns)
        try md.write(to: folder.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8)
        if deleteAudio, let source { try? FileManager.default.removeItem(at: source) } // asked for: only the transcript stays
        try FileManager.default.removeItem(at: dir)
    }

    /// The audio of any file AVFoundation reads (audio or video), as a 16 kHz mono call track. A Cryo recording saved
    /// with two tracks (`split`) gives back its mic track too, so "Me" survives transcribing it again. Written next door
    /// and moved in when complete, so a half-read file never looks like a recording waiting for transcription.
    static func extract(_ source: URL, into dir: URL, split: Bool = false) async throws {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure("\(source.lastPathComponent) has no audio.") }
        let names = split && tracks.count == 2 ? ["mic.caf", "call.caf"] : ["call.caf"]
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        for (track, name) in zip(tracks, names) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            reader.add(output)
            reader.startReading()
            var out: Track? = try Track(temp.appendingPathComponent(name))
            while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
                var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 4, destination: &samples)
                out?.append(samples, count: samples.count, rate: 16000)
            }
            out = nil // closes the file
            guard reader.status == .completed else {
                throw Failure("Couldn't read \(source.lastPathComponent): \(reader.error?.localizedDescription ?? "unknown error").")
            }
        }
        try FileManager.default.createDirectory(at: Meetings.pending, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.moveItem(at: temp, to: dir)
    }

    static func length(_ url: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// The mic and call tracks as one AAC file with two mono tracks, mic first (about 30 MB an hour). Players play both
    /// together; `extract` takes them apart again.
    static func save(_ tracks: [URL], to url: URL) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let composition = AVMutableComposition()
        for (i, track) in tracks.enumerated() {
            guard let input = try? AVAudioFile(forReading: track) else { continue } // not recorded
            let aac = temp.appendingPathComponent("\(i).m4a")
            do { // closes the AAC file before it's read
                let out = try AVAudioFile(forWriting: aac, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: input.processingFormat.sampleRate,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
                ], commonFormat: .pcmFormatFloat32, interleaved: false)
                let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16000 * 10)!
                while (try? input.read(into: buffer)) != nil, buffer.frameLength > 0 { try out.write(from: buffer) }
            }
            let asset = AVURLAsset(url: aac)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let range = try await source.load(.timeRange)
            try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?
                .insertTimeRange(range, of: source, at: .zero)
        }
        guard !composition.tracks.isEmpty,
              let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { return }
        export.outputURL = url
        export.outputFileType = .mp4 // .m4a cuts every track to the first one's length (same container otherwise)
        await export.export()
        if let error = export.error { throw error }
    }
}
