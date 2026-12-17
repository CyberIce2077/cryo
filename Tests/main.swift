import Foundation

// `make check`: transcript assembly, the meeting folder and the MCP tools, without audio or models.

func w(_ text: String, _ start: Double) -> Word { Word(text: text, start: start, end: start + 0.3) }

// Call audio split by the diarizer; the mic hears me, plus an echo of speaker B through the laptop speakers.
let call = [w("Hi", 0), w("all.", 0.4), w("Thanks", 5), w("Ann.", 5.4), w("Bye.", 9)]
let segments = [Segment(speaker: "S7", start: 0, end: 1), Segment(speaker: "S2", start: 4.9, end: 6), Segment(speaker: "S7", start: 8.8, end: 9.5)]
let mic = [w("Hello,", 2), w("Ann", 2.4), w("here.", 2.8), w("thanks", 5.1), w("Ann", 5.5)]
let turns = Transcript.turns(me: mic, others: call, segments: segments)
assert(turns.map(\.speaker) == ["Speaker 1", "Me", "Speaker 2", "Speaker 1"], "\(turns.map(\.speaker))")
assert(turns.map(\.text) == ["Hi all.", "Hello, Ann here.", "Thanks Ann.", "Bye."], "\(turns.map(\.text))")
assert(Transcript.speaker(of: w("x", 3), in: segments) == "S2") // in a gap: the nearer segment

// I start talking right after the echo ends, with no pause: my words stay, the echo goes, and so do misheard echo bits.
let tight = Transcript.turns(me: [w("hi", 0.1), w("ol", 0.5), w("Sure.", 0.9), w("Go", 1.3)], others: [w("Hi", 0), w("all.", 0.4)], segments: [])
assert(tight.map(\.text) == ["Hi all.", "Sure. Go"], "\(tight.map(\.text))")
assert(Transcript.group([(w("a", 0), "Me"), (w("b", 3), "Me")]).count == 2) // a pause starts a new turn

let md = Transcript.markdown(title: "Meeting", duration: 3725, turns: turns)
assert(md.hasPrefix("# Meeting\n\n1 h 02 min · 3 speakers\n\n**Speaker 1** [00:00:00]: Hi all.\n\n**Me** [00:00:02]: Hello, Ann here."), md)
assert(Transcript.markdown(title: "M", duration: 20, turns: []).contains("1 min · 0 speakers\n\nNo speech was detected."))
let shown = Browser.render(md).string
assert(shown.hasPrefix("1 h 02 min · 3 speakers\nSpeaker 1\t00:00:00\tHi all.\nMe\t00:00:02\tHello, Ann here.\n") && !shown.contains("**"), shown)

// Live transcript: call speakers named as in the full transcript; mic words wait until the call is past them, echo goes.
var live = LiveText(call: true)
live.add(mic: [w("Hello", 0), w("there.", 0.5), w("good", 1.05)])
assert(live.turns.isEmpty) // the call isn't transcribed that far yet
live.add(call: [w("Good", 1), w("morning.", 1.4)], segments: [Segment(speaker: "4", start: 0.9, end: 2)], heardUntil: 2.5)
assert(live.turns.map(\.text) == ["Hello there.", "Good morning."] && live.turns.map(\.speaker) == ["Me", "Speaker 1"], "\(live.turns.map(\.text))")
live.add(mic: [w("Bob.", 3)])
live.add(call: [w("Hi.", 6)], segments: [Segment(speaker: "7", start: 5.9, end: 6.5)], heardUntil: 7)
live.finish()
assert(live.turns.map(\.speaker) == ["Me", "Speaker 1", "Me", "Speaker 2"], "\(live.turns.map(\.speaker))") // "good" was echo
let liveMd = live.markdown(title: "Meeting", duration: 30, status: nil)
assert(liveMd.hasPrefix("# Meeting\n\nLive · 1 min · 3 speakers\n\n**Me** [00:00:00]: Hello there.") && Browser.render(liveMd).string.contains("Speaker 2\t00:00:06\tHi."), liveMd)
assert(LiveText(call: false).markdown(title: "M", duration: 5, status: nil).contains("Listening…"))

// Phrases: cut at a half-second pause, silence dropped, long speech cut at its quietest moment.
// Speech-like: syllables three times a second (a steady tone is background noise, like a fan).
func tone(_ seconds: Double, _ amplitude: Float = 0.1) -> [Float] {
    (0 ..< Int(seconds * 16000)).map { amplitude * sin(Float($0) * 0.2) * (0.5 - 0.5 * cos(Float($0) * 2 * .pi * 3 / 16000)) }
}
var cutter = Phrases()
assert(cutter.add(tone(3, 0)).isEmpty && cutter.start > 2) // silence, but for under a second of lead-in
var said = cutter.add(tone(2) + tone(0.6, 0))
assert(said.count == 1 && said[0].start > 2 && said[0].start <= 3 && said[0].samples.count >= 32000, "\(said.map(\.start))")
said = cutter.add(tone(8) + tone(0.15, 0.001) + tone(8))
assert(said.count == 1 && abs(Double(said[0].samples.count) / 16000 - 8.4) < 0.25, "\(said.map { $0.samples.count })") // at the dip
said = cutter.flush()
assert(said.count == 1 && cutter.flush().isEmpty)
var hush = Phrases(start: 10)
_ = hush.add(tone(0.5, 0))
assert(hush.flush().isEmpty && hush.start == 10.5)

// The folder: listing, names, and the one-week audio limit.
let root = FileManager.default.temporaryDirectory.appendingPathComponent("cryo-check-\(UUID().uuidString)")
let folder = root.appendingPathComponent("Meetings"), pending = root.appendingPathComponent("Recordings")
try! FileManager.default.createDirectory(at: pending.appendingPathComponent("2026-12-08 1500"), withIntermediateDirectories: true)
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
try! md.write(to: folder.appendingPathComponent("2026-12-08 1430.md"), atomically: true, encoding: .utf8)
for f in ["2026-12-08 1430.m4a", "2026-11-30 0900.m4a", "2026-11-30 0900.md", "holiday.mov", "notes.md", ".DS_Store", "photo.jpg"] {
    FileManager.default.createFile(atPath: folder.appendingPathComponent(f).path, contents: Data())
}
let all = Meetings.all(in: folder, pending: pending)
func find(_ name: String) -> Meeting { all.first { $0.name == name }! }
assert(Set(all.map(\.name)) == ["2026-12-08 1500", "2026-12-08 1430", "2026-11-30 0900", "holiday", "notes"], "\(all.map(\.name))")
assert(find("2026-12-08 1500").details == "Waiting for transcription" && find("2026-12-08 1500").transcript == nil)
assert(find("2026-12-08 1430").details == "1 h 02 min · 3 speakers" && find("2026-12-08 1430").audio != nil)
assert(abs(Meetings.deletion(of: find("2026-12-08 1430"), days: 7)!.timeIntervalSinceNow - 7 * 86400) < 60) // a week after it landed
assert(Meetings.deletion(of: find("2026-12-08 1430"), days: 0) == nil) // kept forever
assert(Meetings.deletion(of: find("holiday"), days: 7) == nil) // no transcript yet: kept until it has one
assert(Meetings.left(6.5 * 86400) == "6 days" && Meetings.left(86400) == "1 day" && Meetings.left(5 * 3600 + 60) == "5 h" && Meetings.left(600) == "< 1 h")
assert(find("holiday").details == "Not transcribed" && find("holiday").audio?.lastPathComponent == "holiday.mov") // dropped in: gets picked up
let week = Date().addingTimeInterval(7 * 86400 + 60)
assert(Meetings.purgeAudio(in: folder, pending: pending, days: 7, now: Date()).isEmpty) // nothing is a week old yet
assert(Meetings.purgeAudio(in: folder, pending: pending, days: 0, now: week).isEmpty) // "Forever"
try! "# x\n\n1 min · 1 speaker\n".write(to: folder.appendingPathComponent("holiday.md"), atomically: true, encoding: .utf8)
assert(Set(Meetings.purgeAudio(in: folder, pending: pending, days: 7, now: week)) == ["2026-11-30 0900.m4a", "2026-12-08 1430.m4a", "holiday.mov"])
assert(FileManager.default.fileExists(atPath: folder.appendingPathComponent("holiday.md").path)) // transcripts stay
assert(Meetings.title("2026-12-08 1430 Interview").hasSuffix(" · Interview") && Meetings.title("holiday") == "holiday")

// MCP: list, read, and no way out of the folder.
MCP.appRunning = { true } // not the real app
func call(_ tool: String, _ args: JSON) -> JSON {
    let reply = MCP.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args]], folder: folder, pending: pending)!
    return reply["result"] as! JSON
}
func text(_ r: JSON) -> String { ((r["content"] as! [JSON])[0]["text"] as! String) }
let listed = try! JSONSerialization.jsonObject(with: Data(text(call("list_meetings", [:])).utf8)) as! [JSON]
assert(listed.count == 5 && listed.contains { $0["name"] as? String == "2026-12-08 1430" && $0["transcript_ready"] as? Bool == true })
assert((try! JSONSerialization.jsonObject(with: Data(text(call("list_meetings", ["limit": 2])).utf8)) as! [JSON]).count == 2)
assert(text(call("get_transcript", ["name": "2026-12-08 1430"])) == md)
assert(call("get_transcript", ["name": "2026-12-08 1500"])["isError"] as? Bool == true)
// No live transcript: listed as such, and asking for it says why.
assert(listed.allSatisfy { $0["live_transcript"] as? Bool == false })
let noLive = call("get_transcript", ["name": "2026-12-08 1430", "live": true])
assert(noLive["isError"] as? Bool == true && text(noLive).contains("no live transcript"), text(noLive))
assert(call("get_transcript", ["name": "../../.ssh/id_rsa"])["isError"] as? Bool == true)
let tools = MCP.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])!["result"] as! JSON
assert((tools["tools"] as! [JSON]).count == 5)
assert(MCP.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)

// MCP: import a file to transcribe. A copy, complete before it shows up, never over another meeting unless asked.
let inbox = root.appendingPathComponent("Inbox"), downloads = root.appendingPathComponent("Downloads")
try! FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
for f in ["RE12.mp3", "RE34.WAV", "notes.txt"] { FileManager.default.createFile(atPath: downloads.appendingPathComponent(f).path, contents: Data(f.utf8)) }
func put(_ args: JSON) -> JSON {
    MCP.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "import_file", "arguments": args]], folder: inbox, pending: pending)!["result"] as! JSON
}
func inboxFiles() -> [String] { (try! FileManager.default.contentsOfDirectory(atPath: inbox.path)).sorted() }
let mp3 = downloads.appendingPathComponent("RE12.mp3").path, wav = downloads.appendingPathComponent("RE34.WAV").path
let got = try! JSONSerialization.jsonObject(with: Data(text(put(["path": mp3, "name": " 2026-12-08 2105 Support call "])).utf8)) as! JSON
assert(got["name"] as? String == "2026-12-08 2105 Support call" && got["transcript_ready"] as? Bool == false && got["details"] as? String == "Not transcribed", "\(got)")
assert(got["start"] as? String == MCP.iso.string(from: Meetings.date(of: "2026-12-08 2105")!)) // dated by its name
assert(inboxFiles() == ["2026-12-08 2105 Support call.mp3"]) // no temporary file left behind
assert(try! Data(contentsOf: inbox.appendingPathComponent("2026-12-08 2105 Support call.mp3")) == Data("RE12.mp3".utf8))
assert(FileManager.default.fileExists(atPath: mp3)) // the original stays
assert(got["note"] == nil && !Meetings.deletesAudio(inbox.appendingPathComponent("2026-12-08 2105 Support call.mp3"))) // kept by default
assert(text(put(["path": "~/../../" + mp3.dropFirst()])).contains("\"name\":\"RE12\"")) // ~ works; default name: the file's
assert(put(["path": mp3])["isError"] as? Bool == true) // RE12 is taken
assert(inboxFiles() == ["2026-12-08 2105 Support call.mp3", "RE12.mp3"])
try! "# x\n\n1 min · 1 speaker\n".write(to: inbox.appendingPathComponent("RE12.md"), atomically: true, encoding: .utf8)
var discarded: [String] = []
MCP.discard = { discarded.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) } // the real one uses the Trash
assert(text(put(["path": wav, "name": "RE12", "replace": true])).contains("\"transcript_ready\":false"))
assert(discarded.sorted() == ["RE12.md", "RE12.mp3"] && inboxFiles() == ["2026-12-08 2105 Support call.mp3", "RE12.wav"], "\(inboxFiles())")
for bad: JSON in [["path": downloads.appendingPathComponent("notes.txt").path], ["path": "RE12.mp3"], ["path": downloads.path + "/nope.mp3"],
                  ["path": downloads.path], ["path": wav, "name": "../x"], ["path": wav, "name": ".x"], ["path": wav, "name": "  "],
                  ["path": wav, "name": "2026-12-08 1430"], ["path": wav, "name": "2026-12-08 1430 (2)"], // names of Cryo's recordings
                  ["path": wav, "name": "2026-12-08 1500", "replace": true]] { // the last one is still waiting for transcription
    assert(put(bad)["isError"] as? Bool == true, "\(bad)")
}
assert(inboxFiles() == ["2026-12-08 2105 Support call.mp3", "RE12.wav"] && discarded.count == 2)

// get_transcript waits for a transcript when asked.
func read(_ args: JSON) -> JSON {
    MCP.handle(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "get_transcript", "arguments": args]], folder: inbox, pending: pending)!["result"] as! JSON
}
let notReady = read(["name": "RE12"])
assert(notReady["isError"] as? Bool == true && text(notReady).contains("not transcribed. Pass wait_seconds"), text(notReady))
let waitStart = Date()
assert(text(read(["name": "RE12", "wait_seconds": 1])).contains("after 1 s") && Date().timeIntervalSince(waitStart) >= 1)
DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
    try! "# RE12\n\n1 min · 1 speaker\n\n**Speaker 1** [00:00:01]: Hello.\n".write(to: inbox.appendingPathComponent("RE12.md"), atomically: true, encoding: .utf8)
}
assert(text(read(["name": "RE12", "wait_seconds": 30])).hasSuffix("Hello.\n"))

// delete_audio: the copy is marked, so the app deletes it once the transcript is written.
let quiet = try! JSONSerialization.jsonObject(with: Data(text(put(["path": wav, "name": "Private call", "delete_audio": true])).utf8)) as! JSON
assert(quiet["name"] as? String == "Private call" && Meetings.deletesAudio(inbox.appendingPathComponent("Private call.wav")))

// The app couldn't transcribe it: list_meetings says so, and get_transcript answers at once instead of waiting.
Jobs.add("Private call", source: inbox.appendingPathComponent("Private call.wav"), pending: pending)
assert(Jobs.take(pending: pending)?.name == "Private call" && Jobs.running(pending: pending) == "Private call")
Jobs.finish("Private call", error: "Private call.wav has no audio.", pending: pending)
let failedCall = Meetings.all(in: inbox, pending: pending).first { $0.name == "Private call" }!
assert(failedCall.failure == "Private call.wav has no audio." && failedCall.details == "Couldn't transcribe: Private call.wav has no audio.")
let listedFailure = (try! JSONSerialization.jsonObject(with: Data(text(MCP.handle(["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "list_meetings", "arguments": [:]]], folder: inbox, pending: pending)!["result"] as! JSON).utf8)) as! [JSON])
assert(listedFailure.first { $0["name"] as? String == "Private call" }?["failed"] as? String == "Private call.wav has no audio.")
let failStart = Date(), failed = read(["name": "Private call", "wait_seconds": 30])
assert(failed["isError"] as? Bool == true && text(failed).contains("has no audio. It's tried again") && Date().timeIntervalSince(failStart) < 2, text(failed))
assert(text(put(["path": wav, "name": "Private call", "replace": true])).contains("Not transcribed")) // replaced: the old reason goes
assert(Meetings.all(in: inbox, pending: pending).first { $0.name == "Private call" }?.failure == nil)

// The app isn't running: import_file says so, and get_transcript doesn't wait for nothing.
MCP.appRunning = { false }
assert(text(put(["path": wav, "name": "Closed"])).contains("isn't running"))
let closedStart = Date(), closed = read(["name": "Closed", "wait_seconds": 30])
assert(text(closed).contains("isn't running") && Date().timeIntervalSince(closedStart) < 2, text(closed))
MCP.appRunning = { true }

// delete_meeting: imported meetings only, for good, never while the app is transcribing it.
func drop(_ name: String) -> JSON {
    MCP.handle(["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "delete_meeting", "arguments": ["name": name]]], folder: inbox, pending: pending)!["result"] as! JSON
}
assert(Meetings.isRecording("2026-12-08 1430") && Meetings.isRecording("2026-12-08 1430 (12)") && !Meetings.isRecording("2026-12-08 1430 Support call")
    && !Meetings.isRecording("RE12") && !Meetings.isRecording("2026-12-08 14:30"))
assert(Meetings.files(of: "RE12", in: inbox).map(\.lastPathComponent) == ["RE12.wav", "RE12.md"]) // media first
assert(text(drop("Nope")).contains("No meeting named"))
assert(text(drop("2026-12-08 1500")).contains("own recordings")) // a recording (still waiting, too)
Jobs.add("RE12", source: inbox.appendingPathComponent("RE12.wav"), pending: pending)
assert(Jobs.take(pending: pending)?.name == "RE12")
assert(drop("RE12")["isError"] as? Bool == true && Meetings.files(of: "RE12", in: inbox).count == 2)
assert(put(["path": wav, "name": "RE12", "replace": true])["isError"] as? Bool == true) // nor replaced
Jobs.finish("RE12", error: nil, pending: pending)
assert(Jobs.running(pending: pending) == nil && Jobs.failures(pending: pending).isEmpty)
try! FileManager.default.createDirectory(at: pending.appendingPathComponent("Call in progress"), withIntermediateDirectories: true)
FileManager.default.createFile(atPath: inbox.appendingPathComponent("Call in progress.mp3").path, contents: Data())
assert(text(drop("Call in progress")).contains("being transcribed"))
Jobs.add("RE12", source: inbox.appendingPathComponent("RE12.wav"), pending: pending)
_ = Jobs.take(pending: pending)
Jobs.finish("RE12", error: "x", pending: pending)
assert(text(drop("RE12")) == "Deleted RE12 for good: RE12.wav, RE12.md." && Meetings.files(of: "RE12", in: inbox).isEmpty)
assert(Jobs.failures(pending: pending)["RE12"] == nil)
assert(drop("RE12")["isError"] as? Bool == true) // gone
assert(FileManager.default.fileExists(atPath: wav)) // the file it came from stays

// The transcription queue (jobs.sqlite): oldest first, one row per meeting, gone files dropped, survives a restart.
let jobs = root.appendingPathComponent("Jobs/Recordings")
for n in ["A", "B", "C"] { try! FileManager.default.createDirectory(at: jobs.appendingPathComponent(n), withIntermediateDirectories: true) }
for n in ["A", "B", "A", "C"] { Jobs.add(n, pending: jobs) }
assert(Jobs.queued(pending: jobs) == ["A", "B", "C"])
try! FileManager.default.removeItem(at: jobs.appendingPathComponent("B")) // deleted while it waited
assert(Jobs.take(pending: jobs)?.name == "A" && Jobs.take(pending: jobs)?.name == "C" && Jobs.take(pending: jobs) == nil)
Jobs.add("A", pending: jobs) // running: not queued twice
assert(Jobs.queued(pending: jobs).isEmpty)
Jobs.finish("A", error: "broken", pending: jobs) // C is left running, as if Cryo crashed
assert(Jobs.failures(pending: jobs)["A"]?.reason == "broken" && Meetings.all(in: root, pending: jobs).first { $0.name == "A" }?.failure == "broken")
Jobs.add("A", again: false, pending: jobs) // launch: failed stays failed
assert(Jobs.queued(pending: jobs).isEmpty)
Jobs.recover(pending: jobs) // the next launch: both again, while they have tries left
assert(Set(Jobs.queued(pending: jobs)) == ["A", "C"] && Jobs.failures(pending: jobs).isEmpty)
assert(Jobs.tries == 3)
for _ in 1...2 { // two more crashes mid-job: three tries in all, then it stops there
    _ = Jobs.take(pending: jobs)
    _ = Jobs.take(pending: jobs)
    Jobs.recover(pending: jobs)
}
assert(Jobs.failures(pending: jobs)["C"]?.reason == "Cryo quit while transcribing it." && Jobs.queued(pending: jobs).isEmpty)
Jobs.add("C", pending: jobs) // Try Again: fresh tries
assert(Jobs.queued(pending: jobs) == ["C"])
Jobs.remove("C", pending: jobs) // deleted from the menu
assert(Jobs.queued(pending: jobs).isEmpty)

// Transcripts past the limit go with their audio; recent ones and recordings still waiting stay.
for f in ["2025-06-01 1000.md", "2025-06-01 1000.m4a", "2025-06-02 1000.md", "2026-12-01 1000.md", "2026-12-01 1000.m4a"] {
    FileManager.default.createFile(atPath: folder.appendingPathComponent(f).path, contents: Data())
}
try! FileManager.default.createDirectory(at: pending.appendingPathComponent("2025-06-02 1000"), withIntermediateDirectories: true)
func exists(_ f: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(f).path) }
let dec9 = Meetings.date(of: "2026-12-09 0000")!
assert(Meetings.purgeTranscripts(in: folder, pending: pending, days: 0, now: .distantFuture).isEmpty) // "Forever"
assert(Meetings.purgeTranscripts(in: folder, pending: pending, days: 365, now: dec9) == ["2025-06-01 1000.m4a", "2025-06-01 1000.md"])
assert(exists("2026-12-01 1000.md") && exists("2026-12-01 1000.m4a") && exists("2026-12-08 1430.md")) // recent: kept
assert(exists("2025-06-02 1000.md")) // waiting: untouched

// Order: undated meetings count from when they were added to the folder, so one put back after deleting goes on top.
let order = root.appendingPathComponent("Order"), none = root.appendingPathComponent("None"), away = root.appendingPathComponent("Away")
for d in [order, away] { try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
for name in ["first", "second"] {
    for ext in ["mov", "md"] { FileManager.default.createFile(atPath: order.appendingPathComponent("\(name).\(ext)").path, contents: Data("x".utf8)) }
    Thread.sleep(forTimeInterval: 1.1) // the folder's "date added" has one-second steps
}
assert(Meetings.all(in: order, pending: none).map(\.name) == ["second", "first"])
for ext in ["mov", "md"] { // delete and put back
    try! FileManager.default.moveItem(at: order.appendingPathComponent("first.\(ext)"), to: away.appendingPathComponent("first.\(ext)"))
    try! FileManager.default.moveItem(at: away.appendingPathComponent("first.\(ext)"), to: order.appendingPathComponent("first.\(ext)"))
}
assert(Meetings.all(in: order, pending: none).map(\.name) == ["first", "second"])
Thread.sleep(forTimeInterval: 1.1)
FileManager.default.createFile(atPath: order.appendingPathComponent("2026-12-08 1202.md").path, contents: Data("x".utf8)) // a recording, done last
assert(Meetings.all(in: order, pending: none).first?.name == "2026-12-08 1202") // arrived last: on top, whatever its name says
assert(Meetings.all(in: order, pending: none).first?.date == Meetings.date(of: "2026-12-08 1202")) // its own date stays the recording's
try! FileManager.default.removeItem(at: order.appendingPathComponent("2026-12-08 1202.md"))
let first = { Meetings.all(in: order, pending: none).first { $0.name == "first" }! }
assert(!Meetings.stale(first())) // put back together: the transcript still matches
let later = Date().addingTimeInterval(120)
try! FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: order.appendingPathComponent("first.mov").path)
assert(Meetings.stale(first())) // the recording changed after it was transcribed: transcribe it again

// Search: a full-text index of the turns, kept in step with the folder.
Index.url = root.appendingPathComponent("index.sqlite")
let notes = root.appendingPathComponent("Search")
try! FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
func note(_ name: String, _ turns: [(String, String, String)]) {
    let body = turns.map { "**\($0.0)** [\($0.1)]: \($0.2)" }.joined(separator: "\n\n")
    try! "# Meeting\n\n10 min · 2 speakers\n\n\(body)\n".write(to: notes.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
}
note("2026-11-02 1000", [("Me", "00:00:05", "Let's plan the release for Friday."), ("Speaker 1", "00:01:10", "I deployed the staging build yesterday."),
                         ("Speaker 2", "00:02:00", "Budget review is next.")])
note("2026-12-01 0900", [("Me", "00:00:10", "Deploying today, deploy everything, we keep deploying."), ("Speaker 1", "00:05:00", "Lunch?")])
assert(Index.search("deploy").isEmpty && !FileManager.default.fileExists(atPath: Index.url.path)) // searching never builds it
let built = Index.sync(folder: notes)
assert(built.added == 2 && built.updated == 0 && built.removed == 0)
assert(!Index.sync(folder: notes).any) // nothing changed
let deploy = Index.search("deploy")
assert(deploy.map(\.meeting) == ["2026-12-01 0900", "2026-11-02 1000"], "\(deploy.map(\.meeting))") // stemmed, most matches first
assert(deploy[1].speaker == "Speaker 1" && deploy[1].time == "00:01:10" && deploy[1].snippet == "I [deployed] the staging build yesterday.", deploy[1].snippet)
assert(deploy[1].date == Meetings.date(of: "2026-11-02 1000"))
assert(Index.search("deploy", speaker: "Speaker 1").map(\.time) == ["00:01:10"])
assert(Index.search("deploy", from: Meetings.date(of: "2026-11-30 0000")).map(\.meeting) == ["2026-12-01 0900"])
assert(Index.search("deploy", to: Meetings.date(of: "2026-11-30 0000")).map(\.meeting) == ["2026-11-02 1000"])
assert(Index.search("\"staging build\"").count == 1 && Index.search("\"build staging\"").isEmpty) // phrases
assert(Index.search("lunch OR budget").count == 2 && Index.search("deploy NOT staging").count == 1)
assert(Index.search("me").isEmpty) // speaker labels aren't searched as text
assert(Index.search("\"deploy").count == 2 && Index.search("deploy-staging (").isEmpty) // not FTS5 syntax: plain words
assert(Index.meetings(matching: "budg") == ["2026-11-02 1000"] && Index.meetings(matching: "deplo frid").isEmpty)
note("2026-11-02 1000", [("Me", "00:00:05", "Pizza for lunch.")]) // edited: read again
try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: notes.appendingPathComponent("2026-11-02 1000.md").path)
assert(Index.sync(folder: notes).updated == 1)
assert(Index.search("budget").isEmpty && Index.search("pizza").map(\.meeting) == ["2026-11-02 1000"] && Index.search("lunch").count == 2)
try! FileManager.default.removeItem(at: notes.appendingPathComponent("2026-11-02 1000.md")) // deleted: gone from the index
assert(Index.sync(folder: notes).removed == 1)
assert(Index.search("lunch").map(\.meeting) == ["2026-12-01 0900"] && Index.meetings(matching: "pizza").isEmpty)
try! Data("not a database".utf8).write(to: Index.url) // damaged: rebuilt
Index.sync(folder: notes)
assert(Index.search("deploying").count == 1)

// MCP: search, then read around a hit.
func ask(_ tool: String, _ args: JSON) -> JSON {
    MCP.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": tool, "arguments": args]], folder: notes, pending: none)!["result"] as! JSON
}
let hits = try! JSONSerialization.jsonObject(with: Data(text(ask("search_transcripts", ["query": "deploy", "from": "2026-12-01", "to": "2026-12-01"])).utf8)) as! [JSON]
assert(hits.count == 1 && hits[0]["meeting"] as? String == "2026-12-01 0900" && hits[0]["speaker"] as? String == "Me"
    && hits[0]["time"] as? String == "00:00:10" && (hits[0]["snippet"] as? String)?.contains("[Deploying]") == true
    && hits[0]["start"] as? String == MCP.iso.string(from: Meetings.date(of: "2026-12-01 0900")!), "\(hits)")
assert(text(ask("search_transcripts", ["query": "deploy", "to": "2026-11-30"])) == "[]")
assert(ask("search_transcripts", ["query": "deploy", "from": "Dec 1"])["isError"] as? Bool == true)
assert(text(ask("get_transcript", ["name": "2026-12-01 0900", "from": "01:00", "to": "00:05:00"])) == "# Meeting\n\n10 min · 2 speakers\n\n**Speaker 1** [00:05:00]: Lunch?\n")
assert(text(ask("get_transcript", ["name": "2026-12-01 0900", "to": "00:00:10"])).hasSuffix("2 speakers\n\n**Me** [00:00:10]: Deploying today, deploy everything, we keep deploying.\n"))
assert(ask("get_transcript", ["name": "2026-12-01 0900", "from": "ten"])["isError"] as? Bool == true)
note("2026-12-02 1000 Support call", [("Speaker 1", "00:00:03", "My zebra code is fine.")])
Index.sync(folder: notes)
assert(Index.search("zebra").count == 1)
assert(text(ask("delete_meeting", ["name": "2026-12-02 1000 Support call"])).hasPrefix("Deleted"))
assert(Index.search("zebra").isEmpty && Index.search("deploy").count == 1) // out of search at once, the rest untouched

// Agents: a fake home, so the real Claude settings and the real claude command are never touched.
let fakeHome = root.appendingPathComponent("Home"), fakeBin = fakeHome.appendingPathComponent(".local/bin")
Agents.home = fakeHome
Agents.command = "/opt/homebrew/bin/cryo"
Agents.claudeDesktopApp = nil
assert(Agents.state(.claudeDesktop) == .notInstalled)
Agents.claudeDesktopApp = root.appendingPathComponent("Claude.app")
try! FileManager.default.createDirectory(at: Agents.claudeDesktopApp!, withIntermediateDirectories: true)
let desktop = fakeHome.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json")
let backup = URL(fileURLWithPath: desktop.path + ".cryo-backup")
func config() -> JSON { try! JSONSerialization.jsonObject(with: Data(contentsOf: desktop)) as! JSON }
func servers() -> JSON { config()["mcpServers"] as! JSON }
assert(Agents.state(.claudeDesktop) == .notConnected) // no config, not even the folder
try! Agents.connect(.claudeDesktop)
assert(servers()["cryo"] as! JSON as NSDictionary == ["command": "/opt/homebrew/bin/cryo", "args": ["mcp"]])
assert(Agents.state(.claudeDesktop) == .connected && !FileManager.default.fileExists(atPath: backup.path))
let theirs = #"{"globalShortcut": "Cmd+K", "mcpServers": {"cryo": {"command": "/old/Cryo", "args": ["mcp"]}, "files": {"command": "npx", "args": ["-y", "fs"]}}}"#
try! theirs.write(to: desktop, atomically: true, encoding: .utf8)
assert(Agents.state(.claudeDesktop) == .outdated)
try! Agents.connect(.claudeDesktop)
assert(Agents.state(.claudeDesktop) == .connected && (try! String(contentsOf: backup, encoding: .utf8)) == theirs)
assert(config()["globalShortcut"] as? String == "Cmd+K" && servers()["files"] as! JSON as NSDictionary == ["command": "npx", "args": ["-y", "fs"]])
try! Agents.remove(.claudeDesktop)
assert(Agents.state(.claudeDesktop) == .notConnected && servers().keys.sorted() == ["files"] && config()["globalShortcut"] as? String == "Cmd+K")
let broken = Data(#"{"mcpServers": {"#.utf8)
try! broken.write(to: desktop)
do { try Agents.connect(.claudeDesktop); assert(false, "connected over a broken config") } catch { assert(error.localizedDescription.contains("isn't valid JSON")) }
assert(try! Data(contentsOf: desktop) == broken)

// Claude Code: state from ~/.claude.json, changes through a fake claude that logs its arguments.
let log = root.appendingPathComponent("claude.log")
try! FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
try! "#!/bin/sh\necho \"$@\" >> '\(log.path)'\n".write(to: fakeBin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.appendingPathComponent("claude").path)
assert(Agents.cli == fakeBin.appendingPathComponent("claude").path)
func claudeJSON(_ s: String) { try! s.write(to: fakeHome.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8) }
assert(Agents.state(.claudeCode) == .notConnected) // no ~/.claude.json yet
claudeJSON(#"{"projects": {}, "mcpServers": {"other": {"type": "http", "url": "https://x"}}}"#)
assert(Agents.state(.claudeCode) == .notConnected)
claudeJSON(#"{"mcpServers": {"cryo": {"type": "stdio", "command": "/opt/homebrew/bin/cryo", "args": ["mcp"], "env": {}}}}"#)
assert(Agents.state(.claudeCode) == .connected)
claudeJSON(#"{"mcpServers": {"cryo": {"type": "stdio", "command": "/Users/x/cryo/build/Cryo.app/Contents/MacOS/Cryo", "args": ["mcp"]}}}"#)
assert(Agents.state(.claudeCode) == .outdated)
// The skill: written with Connect, kept in step with this version, removed with Remove, saved as a zip for uploads.
let skillSource = root.appendingPathComponent("SKILL.md"), skillFile = fakeHome.appendingPathComponent(".claude/skills/cryo/SKILL.md")
try! "v1".write(to: skillSource, atomically: true, encoding: .utf8)
Agents.skill = skillSource
try! Agents.connect(.claudeCode)
assert(try! String(contentsOf: skillFile, encoding: .utf8) == "v1")
try! "v2".write(to: skillSource, atomically: true, encoding: .utf8)
Agents.updateSkill()
assert(try! String(contentsOf: skillFile, encoding: .utf8) == "v2")
let skillZip = root.appendingPathComponent("cryo.zip")
try! Agents.saveSkill(to: skillZip)
try! Agents.saveSkill(to: skillZip) // over an older one
let listing = Process()
listing.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
listing.arguments = ["-1", skillZip.path]
let zipOut = Pipe()
listing.standardOutput = zipOut
try! listing.run(); listing.waitUntilExit()
assert(String(decoding: zipOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").contains("cryo/SKILL.md"))
try! Agents.remove(.claudeCode)
assert(!FileManager.default.fileExists(atPath: skillFile.deletingLastPathComponent().path)) // the empty folder goes too
try! Agents.connect(.claudeCode)
try! "mine".write(to: skillFile.deletingLastPathComponent().appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
try! Agents.remove(.claudeCode)
assert(!FileManager.default.fileExists(atPath: skillFile.path)
    && FileManager.default.fileExists(atPath: skillFile.deletingLastPathComponent().appendingPathComponent("notes.md").path)) // not ours: kept
assert(try! String(contentsOf: log, encoding: .utf8) == """
    mcp remove cryo --scope user
    mcp add cryo --scope user -- /opt/homebrew/bin/cryo mcp
    mcp remove cryo --scope user

    """ + """
    mcp remove cryo --scope user
    mcp add cryo --scope user -- /opt/homebrew/bin/cryo mcp
    mcp remove cryo --scope user

    """)

// Recording calls on their own: a browser on the mic for 5 s starts, 30 s without one stops.
func browser(_ id: String, safari: Bool = false) -> String? { AutoRecord.app(for: id) { $0 == "com.apple.Safari" && safari }?.name }
assert(browser("com.google.Chrome.helper") == "Chrome" && browser("org.mozilla.firefox") == "Firefox" && browser("com.brave.Browser.helper") == "Brave")
assert(browser("com.microsoft.edgemac.helper") == "Edge" && browser("com.google.ChromeRemoteDesktop") == nil && browser("us.zoom.xos") == nil)
assert(browser("com.apple.WebKit.GPU") == nil && browser("com.apple.WebKit.GPU", safari: true) == "Safari") // WebKit counts only with Safari open
let t0 = Date(), both: Set = ["Chrome", "Safari"]
func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
var rule = CallRule()
assert(rule.update(running: ["Chrome"], on: both, now: at(0)) == nil)
assert(rule.update(running: [], on: both, now: at(2)) == nil) // a blip
assert(rule.update(running: ["Chrome"], on: both, now: at(3)) == nil)
assert(rule.update(running: ["Chrome"], on: both, now: at(7)) == nil) // 4 s since it came back
assert(rule.update(running: ["Chrome"], on: both, now: at(8)) == .start("Chrome"))
assert(rule.update(running: ["Chrome"], on: both, now: at(9)) == nil && rule.recording)
assert(rule.update(running: [], on: both, now: at(10)) == nil)
assert(rule.update(running: [], on: both, now: at(19)) == nil)
assert(rule.update(running: ["Chrome"], on: both, now: at(19.5)) == nil) // back within 10 s: keeps recording
assert(rule.update(running: [], on: both, now: at(20)) == nil)
assert(rule.update(running: [], on: both, now: at(29)) == nil)
assert(rule.update(running: [], on: both, now: at(30)) == .stop && !rule.recording)
assert(rule.update(running: [], on: both, now: at(200)) == nil)
var switches = CallRule()
assert(switches.update(running: ["Chrome"], on: ["Safari"], now: at(0)) == nil && switches.update(running: ["Chrome"], on: ["Safari"], now: at(60)) == nil) // app off
assert(switches.update(running: ["Chrome", "Safari"], on: [], now: at(61)) == nil && switches.update(running: ["Chrome", "Safari"], on: [], now: at(90)) == nil) // all off
assert(switches.update(running: ["Chrome", "Safari"], on: both, now: at(91)) == .start("Chrome")) // turned on mid-call: on the mic longest
var hand = CallRule()
assert(hand.update(running: ["Safari"], on: both, now: at(0)) == nil && hand.update(running: ["Safari"], on: both, now: at(5)) == .start("Safari"))
hand.stoppedByHand()
assert(hand.update(running: ["Safari"], on: both, now: at(60)) == nil) // same call: not again
assert(hand.update(running: [], on: both, now: at(61)) == nil) // call over
assert(hand.update(running: ["Safari"], on: both, now: at(62)) == nil)
assert(hand.update(running: ["Safari"], on: both, now: at(67)) == .start("Safari")) // the next call

try? FileManager.default.removeItem(at: root)
print("ok")
