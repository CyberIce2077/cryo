import Foundation

// Turns timed words from the two tracks into a speaker-labelled Markdown transcript.
// Kept free of FluidAudio so `make check` can test it with plain swiftc.

struct Word {
    let text: String
    let start: Double
    let end: Double
}

/// A stretch of call audio the diarizer gave to one speaker.
struct Segment {
    let speaker: String
    let start: Double
    let end: Double
}

struct Turn {
    var speaker: String
    var words: [Word]
    var start: Double { words[0].start }
    var text: String { words.map(\.text).joined(separator: " ") }
}

enum Transcript {
    static let me = "Me"

    /// The mic track is "Me". Call audio is split by the diarizer into Speaker 1, 2… in order of first appearance.
    static func turns(me: [Word], others: [Word], segments: [Segment]) -> [Turn] {
        let mine = group(withoutEcho(me, call: others).map { ($0, Transcript.me) })
        let theirs = group(others.map { ($0, speaker(of: $0, in: segments)) })
        var names: [String: String] = [:]
        return (mine + theirs).sorted { $0.start < $1.start }.map { turn in
            guard turn.speaker != Transcript.me else { return turn }
            var t = turn
            t.speaker = names[turn.speaker] ?? {
                let name = "Speaker \(names.count + 1)"
                names[turn.speaker] = name
                return name
            }()
            return t
        }
    }

    /// Consecutive words stay in one turn until the speaker changes or someone pauses.
    static func group(_ words: [(Word, String)], pause: Double = 1.5) -> [Turn] {
        var turns: [Turn] = []
        var lastEnd = -Double.infinity
        for (w, speaker) in words {
            if let last = turns.last, last.speaker == speaker, w.start - lastEnd < pause {
                turns[turns.count - 1].words.append(w)
            } else {
                turns.append(Turn(speaker: speaker, words: [w]))
            }
            lastEnd = w.end
        }
        return turns
    }

    /// The diarizer segment overlapping the word most, or the nearest one when the word falls in a gap.
    static func speaker(of w: Word, in segments: [Segment]) -> String {
        // Overlap is negative for a segment that misses the word, so a nearer one still scores higher.
        func overlap(_ s: Segment) -> Double { min(w.end, s.end) - max(w.start, s.start) }
        return segments.max { overlap($0) < overlap($1) }?.speaker ?? "others"
    }

    /// Without headphones the mic also hears the call. An echoed word is one the call track has within two seconds;
    /// a misheard bit of echo is a word said in the middle of a call word, within a second of confirmed echo. With headphones nothing matches,
    /// so talking over someone is kept.
    // ponytail: word matching, not acoustic echo cancellation; try voice processing if echo still slips through.
    static func withoutEcho(_ mic: [Word], call: [Word], window: Double = 2) -> [Word] {
        let heard = Dictionary(grouping: call, by: { key($0.text) })
        let echo = mic.map { w in !key(w.text).isEmpty && heard[key(w.text)]?.contains { abs($0.start - w.start) < window } == true }
        let echoTimes = zip(mic, echo).filter(\.1).map(\.0.start)
        return zip(mic, echo).filter { w, isEcho in
            let mid = (w.start + w.end) / 2
            return !isEcho && !(echoTimes.contains { abs($0 - w.start) < 1 } && call.contains { $0.start <= mid && mid <= $0.end })
        }.map(\.0)
    }

    static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
    }

    static func clock(_ t: Double) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    static func length(_ seconds: Double) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return m < 60 ? "\(m) min" : String(format: "%d h %02d min", m / 60, m % 60)
    }

    /// Line three ("42 min · 3 speakers") doubles as the meeting's one-line description in the menu and MCP.
    static func markdown(title: String, duration: Double, turns: [Turn]) -> String {
        let speakers = Set(turns.map(\.speaker)).count
        var md = "# \(title)\n\n\(length(duration)) · \(speakers) speaker\(speakers == 1 ? "" : "s")\n\n"
        if turns.isEmpty { md += "No speech was detected.\n" }
        for t in turns { md += "**\(t.speaker)** [\(clock(t.start))]: \(t.text)\n\n" }
        return md
    }
}

/// The live transcript so far, from phrases of each track as they're transcribed (each track's in time order). Labelled
/// like the full transcript: Me, and the call split into Speaker 1, 2… A mic word is shown once the call is
/// transcribed past it, so echo of the call is dropped the same way.
struct LiveText {
    private(set) var me: [Word] = []
    private(set) var others: [Word] = []
    private(set) var segments: [Segment] = []
    private var heard: Double // the call is transcribed up to here

    /// `call`: system audio is recorded too. Without it, mic words show at once.
    init(call: Bool) { heard = call ? 0 : .infinity }

    mutating func add(mic words: [Word]) { me += words }

    /// `heardUntil`: the call is transcribed up to there, so no echo of mic words before it can still turn up.
    mutating func add(call words: [Word], segments: [Segment], heardUntil: Double) {
        others += words
        self.segments += segments
        heard = max(heard, heardUntil)
    }

    /// Both tracks are done: the held-back mic words count too.
    mutating func finish() { heard = .infinity }

    var isEmpty: Bool { me.isEmpty && others.isEmpty }

    var turns: [Turn] { Transcript.turns(me: Array(me.prefix(shownMine)), others: others, segments: segments) }

    /// Mic words checked against the call (the call is transcribed well past them).
    var shownMine: Int { me.firstIndex { $0.end + 1.5 > heard } ?? me.count }

    /// Cryo's transcript Markdown, so the Meetings window shows it the same way; a status line (loading, a failure)
    /// goes above the turns.
    func markdown(title: String, duration: Double, status: String?) -> String {
        let t = turns, speakers = Set(t.map(\.speaker)).count
        var md = "# \(title)\n\nLive · \(Transcript.length(duration)) · \(speakers) speaker\(speakers == 1 ? "" : "s")\n\n"
        if let status { md += status + "\n\n" } else if t.isEmpty { md += "Listening…\n\n" }
        for turn in t { md += "**\(turn.speaker)** [\(Transcript.clock(turn.start))]: \(turn.text)\n\n" }
        return md
    }
}

/// One track (16 kHz) cut into phrases at pauses, so each can be transcribed on its own as soon as it ends. Silence is
/// dropped. A pause is half a second of 0.1 s frames below the noise floor's level; long speech is cut at its quietest
/// moment, so a phrase is at most `longest` seconds.
struct Phrases {
    static let rate = 16000.0
    private static let frame = 1600, pause = 5, shortest = 10 // frames
    private let longest: Int
    /// Seconds into the session of the first sample still here: everything before it was handed out or was silence.
    private(set) var start: Double
    private var buffer: [Float] = []
    private var levels: [Float] = [] // RMS of each whole frame in the buffer
    private var floor: Float = 0.01 // the background level, adapting slowly upwards and at once downwards

    init(start: Double = 0, longest: Double = 12) {
        self.start = start
        self.longest = Int(longest * 10)
    }

    private func quiet(_ level: Float) -> Bool { level < max(0.003, floor * 3) }

    /// Each phrase that ended: when it starts (seconds into the session) and its samples.
    mutating func add(_ samples: [Float]) -> [(start: Double, samples: [Float])] {
        buffer += samples
        var out: [(start: Double, samples: [Float])] = []
        while (levels.count + 1) * Phrases.frame <= buffer.count {
            let i = levels.count * Phrases.frame
            let f = buffer[i ..< i + Phrases.frame]
            let level = (f.reduce(0) { $0 + $1 * $1 } / Float(Phrases.frame)).squareRoot()
            floor = level < floor ? level : floor + (level - floor) * 0.005
            levels.append(level)
            if levels.count >= Phrases.shortest, levels.allSatisfy(quiet) {
                cut(levels.count - 2, &out, keep: false) // silence: gone, but for a lead-in
            } else if levels.count >= Phrases.shortest, levels.suffix(Phrases.pause).allSatisfy(quiet) {
                cut(levels.count, &out)
            } else if levels.count >= longest {
                let tail = levels.indices.suffix(longest / 2)
                cut(tail.min { levels[$0] < levels[$1] }! + 1, &out) // after the quietest frame of the second half
            }
        }
        return out
    }

    /// The track ended: what's left, if anyone spoke in it.
    mutating func flush() -> [(start: Double, samples: [Float])] {
        var out: [(start: Double, samples: [Float])] = []
        let rest = buffer.count - levels.count * Phrases.frame
        let loud = levels.contains { !quiet($0) } || (rest > 0 && buffer.suffix(rest).contains { abs($0) > max(0.003, floor * 3) * 2 })
        levels = buffer.isEmpty ? [] : Array(repeating: 0, count: (buffer.count + Phrases.frame - 1) / Phrases.frame)
        cut(levels.count, &out, keep: loud)
        return out
    }

    /// Hands out (or drops) the first `frames` frames.
    private mutating func cut(_ frames: Int, _ out: inout [(start: Double, samples: [Float])], keep: Bool = true) {
        let n = min(frames * Phrases.frame, buffer.count)
        if keep, n > 0 { out.append((start, Array(buffer[..<n]))) }
        buffer.removeFirst(n)
        levels.removeFirst(min(frames, levels.count))
        start += Double(n) / Phrases.rate
    }
}
