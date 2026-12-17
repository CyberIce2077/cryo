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

/// Live captions from two streaming models, mic (Me) and call (Them). Tokens arrive in batches, each track's in time
/// order. A mic word is shown once the call has been heard past it, so echo of the call is dropped as in the transcript.
struct LiveText {
    static let them = "Them"
    private(set) var me: [Word] = []
    private(set) var others: [Word] = []
    private var unchecked: [Word] = [] // mic words not yet compared with the call
    private var micTail: Word? // the last word of each track, which the next batch may continue
    private var callTail: Word?
    private var heard: Double // the call is decoded up to here

    /// `call`: system audio is recorded too. Without it, mic words show at once.
    init(call: Bool) { heard = call ? 0 : .infinity }

    /// `heardUntil`: how far the track is decoded, so a word ending well before it is complete, and on the call, no
    /// echo of mic words before it can still turn up.
    mutating func add(mic tokens: [Word], heardUntil: Double) {
        unchecked += LiveText.join(tokens, &micTail, until: heardUntil)
        settle()
    }

    mutating func add(call tokens: [Word], heardUntil: Double) {
        others += LiveText.join(tokens, &callTail, until: heardUntil)
        heard = max(heard, heardUntil)
        settle()
    }

    /// Both streams are done: the held-back words count too.
    mutating func finish() {
        unchecked += [micTail].compactMap { $0 }.filter { !$0.text.isEmpty }
        others += [callTail].compactMap { $0 }.filter { !$0.text.isEmpty }
        micTail = nil
        callTail = nil
        heard = .infinity
        settle()
    }

    /// Labelled only once both sides have spoken; a talk heard through the mic is just text.
    var turns: [Turn] {
        let both = !me.isEmpty && !others.isEmpty
        let mine = Transcript.group(me.map { ($0, both ? Transcript.me : "") }, pause: 3)
        let theirs = Transcript.group(others.map { ($0, both ? LiveText.them : "") }, pause: 3)
        return (mine + theirs).sorted { $0.start < $1.start }
    }

    var isEmpty: Bool { me.isEmpty && others.isEmpty }

    private mutating func settle() {
        let ready = unchecked.prefix { $0.end + 1.5 <= heard }
        guard let first = ready.first else { return }
        unchecked.removeFirst(ready.count)
        // Only call words near these can be their echo; the call's words are in time order.
        let from = others.lastIndex { $0.start < first.start - 3 }.map { $0 + 1 } ?? 0
        me += Transcript.withoutEcho(Array(ready), call: Array(others[from...]), window: 1.5)
    }

    /// Model tokens into words: a token starting with a space or "▁" begins a word, any other continues the last one.
    /// The last word is held back in `tail`, since the next batch may continue it, until the track is decoded past it.
    static func join(_ tokens: [Word], _ tail: inout Word?, until: Double) -> [Word] {
        var words: [Word] = []
        for t in tokens {
            let starts = t.text.hasPrefix(" ") || t.text.hasPrefix("▁")
            let text = t.text.trimmingCharacters(in: CharacterSet(charactersIn: " ▁"))
            guard !text.isEmpty || starts, !(text.hasPrefix("<") && text.hasSuffix(">")) else { continue } // <blank>, <pad>
            if let w = tail, !starts {
                tail = Word(text: w.text + text, start: w.start, end: t.end)
            } else {
                if let w = tail, !w.text.isEmpty { words.append(w) }
                tail = Word(text: text, start: t.start, end: t.end)
            }
        }
        if let w = tail, w.end + 0.5 < until { // a pause after it: the word is done
            if !w.text.isEmpty { words.append(w) }
            tail = nil
        }
        return words
    }
}
