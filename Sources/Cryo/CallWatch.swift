import AppKit
import CoreAudio

/// Which apps start a recording when they pick up the mic, and the switches for them in Settings.
enum AutoRecord {
    /// `bundleIDs[0]` is the app: it and anything under it ("com.google.Chrome.helper") counts. Later IDs are helpers
    /// other apps share too (WebKit's for Safari), so they count only while the app itself is running.
    struct App: Hashable { let name: String; let bundleIDs: [String] }

    static let apps = [
        App(name: "Chrome", bundleIDs: ["com.google.Chrome"]),
        App(name: "Firefox", bundleIDs: ["org.mozilla.firefox", "org.mozilla.plugincontainer"]),
        App(name: "Safari", bundleIDs: ["com.apple.Safari", "com.apple.WebKit.GPU", "com.apple.WebKit.WebContent"]),
        App(name: "Brave", bundleIDs: ["com.brave.Browser"]),
        App(name: "Edge", bundleIDs: ["com.microsoft.edgemac"]),
    ]

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "autoRecord") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoRecord") }
    }

    private static var off: [String] { UserDefaults.standard.stringArray(forKey: "autoRecordOff") ?? [] }
    static func isOn(_ app: App) -> Bool { !off.contains(app.name) }
    static func set(_ app: App, on: Bool) {
        UserDefaults.standard.set(off.filter { $0 != app.name } + (on ? [] : [app.name]), forKey: "autoRecordOff")
    }

    static func installed(_ app: App) -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIDs[0]) != nil }

    /// The app a process with this bundle ID belongs to.
    static func app(for id: String, isRunning: (String) -> Bool) -> App? {
        apps.first { app in
            app.bundleIDs.indices.contains { i in
                (id == app.bundleIDs[i] || id.hasPrefix(app.bundleIDs[i] + ".")) && (i == 0 || isRunning(app.bundleIDs[0]))
            }
        }
    }
}

/// When to start and stop, kept apart from Core Audio so it can be tested.
struct CallRule {
    static let startAfter: TimeInterval = 5 // an app on the mic this long without a break is in a call
    static let stopAfter: TimeInterval = 10 // no watched app on the mic this long: the call is over (Teams already holds it ~20 s after leaving)

    enum Action: Equatable { case start(String), stop }

    private var since: [String: Date] = [:] // app name → on the mic without a break since
    private var quiet: Date? // no watched app on the mic since
    private var held: Set<String> = [] // the user stopped their recording: not again until they let go of the mic
    private(set) var recording = false // a recording this started is running

    /// `running`: watched apps with the mic on now. `on`: the ones allowed to start a recording (none with the switch off).
    mutating func update(running: Set<String>, on: Set<String>, now: Date) -> Action? {
        since = since.filter { running.contains($0.key) }
        for app in running where since[app] == nil { since[app] = now }
        held.formIntersection(running)
        quiet = running.isEmpty ? quiet ?? now : nil
        if recording {
            guard let quiet, now.timeIntervalSince(quiet) >= Self.stopAfter else { return nil }
            recording = false
            return .stop
        }
        let ready = since.filter { on.contains($0.key) && !held.contains($0.key) && now.timeIntervalSince($0.value) >= Self.startAfter }
        guard let app = ready.min(by: { $0.value < $1.value })?.key else { return nil }
        recording = true
        return .start(app)
    }

    mutating func stoppedByHand() {
        recording = false
        held = Set(since.keys)
    }
}

/// Watches which browsers have the mic on, from Core Audio's process objects (macOS 14.2+).
/// It looks every couple of seconds: Core Audio never reports a process's input starting through a listener (tested:
/// only IsRunning fires, and a browser in a call is usually playing sound already), so a listener would miss calls.
final class CallWatch {
    static let every: TimeInterval = 2

    var onStart: (AutoRecord.App) -> Void = { _ in }
    var onStop: () -> Void = {}
    private var rule = CallRule()
    private var timer: Timer?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.every, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 0.5
    }

    /// The user stopped the recording this started; wait for the browser to let go of the mic before starting another.
    func stoppedByHand() { rule.stoppedByHand() }

    private func tick() {
        // Switched off: no looking, unless a recording this started still has to stop when the call ends.
        let running = AutoRecord.enabled || rule.recording ? Self.usingMic() : []
        let on = AutoRecord.enabled ? Set(AutoRecord.apps.filter(AutoRecord.isOn).map(\.name)) : []
        switch rule.update(running: running, on: on, now: Date()) {
        case let .start(name)?: AutoRecord.apps.first { $0.name == name }.map(onStart)
        case .stop?: onStop()
        case nil: break
        }
    }

    /// Watched apps with mic input running now, leaving Cryo itself out.
    static func usingMic() -> Set<String> {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        var names = Set<String>()
        for id in ids {
            var input: UInt32 = 0, pid: pid_t = 0, bundle: Unmanaged<CFString>?
            guard Mic.get(id, kAudioProcessPropertyIsRunningInput, &input) == noErr, input != 0,
                  Mic.get(id, kAudioProcessPropertyPID, &pid) == noErr, pid != getpid(),
                  Mic.get(id, kAudioProcessPropertyBundleID, &bundle) == noErr, let bundle else { continue }
            let app = AutoRecord.app(for: bundle.takeRetainedValue() as String) {
                !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
            }
            if let app { names.insert(app.name) }
        }
        return names
    }
}
