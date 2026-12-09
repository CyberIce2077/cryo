import Foundation

// Turns timed words from the two tracks into a speaker-labelled Markdown transcript.
// Kept free of FluidAudio so `make check` can test it with plain swiftc.

struct Word {
    let text: String
    let start: Double
    let end: Double
}

extension Transcript {
    /// Words with vocabulary corrections: each run of words becomes the listed term, timed across them, keeping the
    /// punctuation after the last one. Ranges count the words before any change; of two that overlap, only the later is kept.
    static func replace(_ words: [Word], _ fixes: [(range: Range<Int>, text: String)]) -> [Word] {
        var out = words, before = words.count
        for fix in fixes.sorted(by: { $0.range.lowerBound > $1.range.lowerBound })
        where !fix.range.isEmpty && fix.range.lowerBound >= 0 && fix.range.upperBound <= before {
            let last = words[fix.range.upperBound - 1].text
            let tail = String(last.reversed().prefix { ".,?!;:".contains($0) }.reversed())
            out.replaceSubrange(fix.range, with: [Word(text: fix.text + tail, start: words[fix.range.lowerBound].start, end: words[fix.range.upperBound - 1].end)])
            before = fix.range.lowerBound
        }
        return out
    }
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
