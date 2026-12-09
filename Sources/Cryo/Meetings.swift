import Foundation

// Where meetings live. A recording is `~/Meetings/2026-12-08 1430.md` plus `.m4a` audio, kept for a while.
// Any other audio or video file dropped into the folder is a meeting too, transcribed to `<its name>.md`.
// A recording waiting for transcription is a folder of raw tracks under Application Support.

struct Meeting {
    let name: String
    let date: Date
    let transcript: URL?
    let audio: URL? // the recording, or the file that was dropped in
    let waiting: Bool // raw tracks are queued for transcription
    /// When it arrived in the folder (or started recording): what the lists sort by, newest first.
    var arrived: Date? = nil
    /// Why the app's last try at transcribing it failed.
    var failure: String? = nil
    var details: String {
        transcript.flatMap(Meetings.describe) ?? failure.map { "Couldn't transcribe: " + $0 } ?? (waiting ? "Waiting for transcription" : "Not transcribed")
    }
    /// When the audio or video is deleted; nil while it's kept.
    var audioDeleted: Date? { Meetings.deletion(of: self) }
}

enum Meetings {
    static let defaultFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Meetings")
    private static let domain = "io.github.cyberice2077.cryo" as CFString

    /// ~/Meetings unless changed in Settings. Kept in Cryo's preferences by bundle id, so `cryo mcp` sees the same
    /// folder whether it's started from the app bundle or a symlink on PATH, and picks up a change while running.
    static var folder: URL {
        get {
            CFPreferencesAppSynchronize(domain)
            let path = CFPreferencesCopyAppValue("folder" as CFString, domain) as? String
            return path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultFolder
        }
        set {
            let custom = newValue.standardizedFileURL != defaultFolder.standardizedFileURL
            CFPreferencesSetAppValue("folder" as CFString, custom ? newValue.path as CFString : nil, domain)
            CFPreferencesAppSynchronize(domain)
        }
    }
    static let pending = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cryo/Recordings")
    static let media: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "caf", "aac", "flac", "mp4", "mov", "m4v"]

    // What the app tells `cryo mcp`, next to the raw recordings: the meeting it's transcribing right now, and why a
    // meeting couldn't be transcribed (one file per meeting holding the reason, gone once it's tried again).
    static func busyFile(_ pending: URL = pending) -> URL { pending.deletingLastPathComponent().appendingPathComponent("transcribing") }
    static func failures(_ pending: URL = pending) -> URL { pending.deletingLastPathComponent().appendingPathComponent("Failed") }
    static func transcribing(pending: URL = pending) -> String? { try? String(contentsOf: busyFile(pending), encoding: .utf8) }
    static func setTranscribing(_ name: String?, pending: URL = pending) {
        guard let name else { try? FileManager.default.removeItem(at: busyFile(pending)); return }
        try? name.write(to: busyFile(pending), atomically: true, encoding: .utf8)
    }
    static func setFailure(_ reason: String?, of name: String, pending: URL = pending) {
        let file = failures(pending).appendingPathComponent(name)
        guard let reason else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: failures(pending), withIntermediateDirectories: true)
        try? reason.write(to: file, atomically: true, encoding: .utf8)
    }

    /// A Cryo recording's own name, "2026-12-08 1430" or "2026-12-08 1430 (2)". Anything else came from a file.
    static func isRecording(_ name: String) -> Bool {
        name.range(of: #"^\d{4}-\d{2}-\d{2} \d{4}( \(\d+\))?$"#, options: .regularExpression) != nil
    }

    /// A meeting's audio or video files, then its transcript: the order to delete them in, since media without a
    /// transcript would be transcribed again.
    static func files(of name: String, in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let mine = all.filter { $0.deletingPathExtension().lastPathComponent == name }
        return mine.filter { media.contains($0.pathExtension.lowercased()) } + mine.filter { $0.pathExtension.lowercased() == "md" }
    }

    /// Set by import_file's delete_audio on the copy it makes (an extended attribute, so it travels with the file):
    /// the app deletes that audio for good once its transcript is written.
    private static let deleteAudioAttribute = "io.github.cyberice2077.cryo.delete-audio"
    static func deletesAudio(_ url: URL) -> Bool { getxattr(url.path, deleteAudioAttribute, nil, 0, 0, 0) >= 0 }
    static func deleteAudioWhenTranscribed(_ url: URL) throws {
        guard setxattr(url.path, deleteAudioAttribute, "1", 1, 0, 0) == 0 else {
            throw Failure("Couldn't mark \(url.lastPathComponent): \(String(cString: strerror(errno))).")
        }
    }

    /// Record what the Mac plays (the others on the call) as well as the mic (Settings, on by default).
    static var systemAudio: Bool {
        get { UserDefaults.standard.object(forKey: "systemAudio") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "systemAudio") }
    }

    /// Names and terms to spell right (Settings): people, clients, products. Empty: transcribed without them.
    static var vocabulary: [String] {
        get { UserDefaults.standard.stringArray(forKey: "vocabulary") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "vocabulary") }
    }

    /// "Reel Electric, Valeria" (commas or lines) as terms. Shorter than 3 letters can't be matched reliably, so they're left out.
    static func terms(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: ",\n")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 && seen.insert($0.lowercased()).inserted }
    }

    /// Days to keep recorded audio (Settings); 0 keeps it forever.
    static var keepDays: Int {
        get { UserDefaults.standard.object(forKey: "keepDays") as? Int ?? 7 }
        set { UserDefaults.standard.set(newValue, forKey: "keepDays") }
    }

    /// Days to keep transcripts, counted from the meeting (Settings); 0 keeps them forever.
    static var keepTranscriptDays: Int {
        get { UserDefaults.standard.object(forKey: "keepTranscriptDays") as? Int ?? 365 }
        set { UserDefaults.standard.set(newValue, forKey: "keepTranscriptDays") }
    }

    private static let format: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f
    }()

    /// "2026-12-08 1430", plus " (2)" if a meeting already started that minute.
    static func newName() -> String {
        let base = format.string(from: Date())
        let taken = Set(all().map(\.name))
        var name = base, n = 2
        while taken.contains(name) {
            name = "\(base) (\(n))"
            n += 1
        }
        return name
    }

    static func date(of name: String) -> Date? {
        name.count >= 15 ? format.date(from: String(name.prefix(15))) : nil
    }

    /// "Tue 8 Dec 2026 14:30", with an imported file's own name after it; other names stay as they are.
    static func title(_ name: String) -> String {
        guard let d = date(of: name) else { return name }
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy HH:mm")
        let rest = name.dropFirst(15).trimmingCharacters(in: .whitespaces)
        return f.string(from: d) + (rest.isEmpty ? "" : " · " + rest)
    }

    /// Newest first: transcripts, audio and video without one yet, and recordings still waiting.
    static func all(in folder: URL = folder, pending: URL = pending) -> [Meeting] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
        let waiting = Set(((try? fm.contentsOfDirectory(atPath: pending.path)) ?? []).filter { !$0.hasPrefix(".") })
        let failed = failures(pending)
        let failedNames = ((try? fm.contentsOfDirectory(atPath: failed.path)) ?? []).filter { !$0.hasPrefix(".") }
        var md: [String: URL] = [:], audio: [String: URL] = [:]
        for f in files {
            let stem = (f as NSString).deletingPathExtension, ext = (f as NSString).pathExtension.lowercased()
            if ext == "md" { md[stem] = folder.appendingPathComponent(f) }
            // A recording's own .m4a wins over another file with the same name.
            if media.contains(ext), audio[stem] == nil || ext == "m4a" { audio[stem] = folder.appendingPathComponent(f) }
        }
        let names = Set(md.keys).union(audio.keys).union(waiting)
        return names.map { name in
            // Lists go by arrival: when its files were added to the folder (a recording still being transcribed: when it
            // started). So whatever came in last, a new recording, a file dropped in or put back, is at the top.
            // The meeting's own date (a recording's name says when it started) is for search ranges and retention.
            let arrived = [md[name], audio[name]].compactMap { $0.flatMap(added) }.min() ?? added(pending.appendingPathComponent(name))
            return Meeting(name: name, date: date(of: name) ?? arrived ?? .distantPast,
                           transcript: md[name], audio: audio[name], waiting: waiting.contains(name), arrived: arrived,
                           failure: failedNames.contains(name) ? (try? String(contentsOf: failed.appendingPathComponent(name), encoding: .utf8)) : nil)
        }.sorted { ($0.arrived ?? $0.date, $0.name) > ($1.arrived ?? $1.date, $1.name) }
    }

    /// The recording was replaced or changed after it was transcribed, so its transcript is out of date. Files put back
    /// together (both added within a minute) don't count.
    static func stale(_ m: Meeting) -> Bool {
        guard let md = m.transcript, let audio = m.audio else { return false }
        func dates(_ url: URL) -> (added: Date, modified: Date)? {
            let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey])
            guard let added = v?.addedToDirectoryDate ?? v?.creationDate, let modified = v?.contentModificationDate else { return nil }
            return (added, modified)
        }
        guard let a = dates(audio), let t = dates(md) else { return false }
        return a.added.timeIntervalSince(t.added) > 60 || a.modified.timeIntervalSince(t.modified) > 60
    }

    /// When the file was put in its folder (moved, copied or written there).
    static func added(_ url: URL) -> Date? {
        let v = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return v?.addedToDirectoryDate ?? v?.creationDate
    }

    /// Line three of the transcript, as Transcript.markdown writes it.
    static func describe(_ md: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: md), let head = try? handle.read(upToCount: 512) else { return nil }
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\n")
        return lines.count > 2 ? lines[2] : nil
    }

    /// Every recording and dropped-in file is deleted `days` after it landed in the folder, but only once it has a
    /// transcript, so nothing is lost untranscribed. nil when it's kept (forever, or no transcript yet).
    static func deletion(of m: Meeting, days: Int = keepDays) -> Date? {
        guard days > 0, m.transcript != nil, let audio = m.audio, let added = added(audio) else { return nil }
        return added.addingTimeInterval(Double(days) * 24 * 3600)
    }

    /// "6 days", "1 day", "5 h", "< 1 h".
    static func left(_ seconds: TimeInterval) -> String {
        let days = Int(seconds / 86400), hours = Int(seconds / 3600)
        if days > 0 { return days == 1 ? "1 day" : "\(days) days" }
        return hours > 0 ? "\(hours) h" : "< 1 h"
    }

    /// Deletes audio and video past their time, for good. Transcripts stay.
    @discardableResult
    static func purgeAudio(in folder: URL = folder, pending: URL = pending, days: Int = keepDays, now: Date = Date()) -> [String] {
        all(in: folder, pending: pending).compactMap { m in
            guard let due = deletion(of: m, days: days), due < now, let audio = m.audio else { return nil }
            guard (try? FileManager.default.removeItem(at: audio)) != nil else { return nil }
            return audio.lastPathComponent
        }
    }

    /// Deletes transcripts of meetings older than `days`, for good, with their audio or video still there:
    /// a media file without a transcript would be transcribed again. The media goes first, so that can't happen.
    @discardableResult
    static func purgeTranscripts(in folder: URL = folder, pending: URL = pending, days: Int = keepTranscriptDays, now: Date = Date()) -> [String] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 24 * 3600)
        return all(in: folder, pending: pending).flatMap { m -> [String] in
            guard !m.waiting, let md = m.transcript, m.date < cutoff,
                  m.audio.map({ (try? FileManager.default.removeItem(at: $0)) != nil }) ?? true,
                  (try? FileManager.default.removeItem(at: md)) != nil else { return [] }
            return [m.audio, md].compactMap { $0?.lastPathComponent }
        }
    }
}
