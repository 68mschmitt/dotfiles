// barsd: SketchyBar event daemon. Replaces the per-event shell scripts on the
// hot paths with one long-running process:
//   - receives every item's events over Mach (items get mach_helper=git.felix.barsd
//     instead of `script`), so hovering/clicking never forks a shell
//   - hover highlight, popup auto-close timer (2s, reset on re-entry)
//   - Rift workspace labels + rift_state (Rift subscriptions call `bar_notify rift`)
//   - workspace gestures: click switches, scroll steps, right-click sends a
//     window (⌥ = stay), with an in-process cursor hold against Rift's warps
//   - clock/date (minute-aligned timer), front app name + per-app "last seen"
//   - Dock badge bubbles (Accessibility, in-process, power-aware interval)
//   - volume scroll (over volume and media) and volume_change (headphones icon),
//     mic mute state of av.mic (the mute follows the default input), via
//     CoreAudio in-process (../audio/Audio.swift)
//   - media popup position + seek bar ticker, paused-media auto-hide
//   - squeeze: measures the layout (`--query` over Mach) and collapses low-priority items
//     where a display is short of room (see "Squeeze")
//   - everything else (clicks, rare events) is dispatched to the item's plugin
//     script from ~/.cache/sketchybar/routes.tsv, with the same env vars
//     SketchyBar would pass.
// Commands go back to SketchyBar over its Mach port (no sketchybar CLI fork).
import AppKit
import ApplicationServices
import CoreAudio
import Foundation

let home = FileManager.default.homeDirectoryForCurrentUser.path
let configDir = "\(home)/.config/sketchybar"
let stateDir = "\(home)/.cache/sketchybar"
// BARSD_RIFT_CLI: tests point this at a wrapper that serves fake workspace JSON.
let riftCli = ProcessInfo.processInfo.environment["BARSD_RIFT_CLI"] ?? "/opt/homebrew/bin/rift-cli"
let popupClose = 2.0

// MARK: - SketchyBar I/O

// Never send from the main thread: SketchyBar's main thread blocks (no timeout)
// while delivering item events to us, so if our receive loop is itself stuck
// sending to SketchyBar both sides only progress on send timeouts, the event
// queues fill up and the bar lags by seconds (worst with several monitors,
// where every mouse move between bars fires a burst of hover/exit events).
// A serial queue keeps the receive loop draining and preserves command order.
let sbQueue = DispatchQueue(label: "barsd.sb", qos: .userInteractive)
func sb(_ args: [String]) {
    guard !args.isEmpty else { return }
    sbQueue.async { sbNow(args) }
}
func sbNow(_ args: [String]) {   // sbQueue only: sends at once, in order with sb()
    guard !args.isEmpty else { return }
    let cstrs = args.map { strdup($0) }
    defer { cstrs.forEach { free($0) } }
    var ptrs: [UnsafePointer<CChar>?] = cstrs.map { UnsafePointer($0) }
    _ = ptrs.withUnsafeMutableBufferPointer { sb_send($0.baseAddress, Int32(args.count)) }
}
func sbQuery(_ args: [String]) -> Any? {   // sbQueue only: `--query …` as parsed JSON
    let cstrs = args.map { strdup($0) }
    defer { cstrs.forEach { free($0) } }
    var ptrs: [UnsafePointer<CChar>?] = cstrs.map { UnsafePointer($0) }
    guard let r = ptrs.withUnsafeMutableBufferPointer({ sb_query($0.baseAddress, Int32(args.count)) })
    else { return nil }
    defer { free(r) }
    return try? JSONSerialization.jsonObject(with: Data(bytes: r, count: strlen(r)))
}

// timeout: kill the child after that many seconds (rift-cli can hang while
// Rift reconciles a display change) and return whatever it printed.
func run(_ path: String, _ args: [String], timeout: Double = 0) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    if timeout > 0 {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

func readFile(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
func writeFile(_ path: String, _ s: String) { try? s.write(toFile: path, atomically: true, encoding: .utf8) }

// MARK: - Palette (colors.sh) and icon map (icon_map.sh)

var colors: [String: String] = [:]
func loadColors() {
    for line in (readFile("\(configDir)/colors.sh") ?? "").split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard l.hasPrefix("export ") else { continue }
        let kv = l.dropFirst(7).split(separator: "=", maxSplits: 1).map(String.init)
        guard kv.count == 2 else { continue }
        var v = kv[1].split(separator: " ").first.map(String.init) ?? ""
        if v.hasPrefix("$") { v = colors[String(v.dropFirst())] ?? v }
        colors[kv[0]] = v
    }
}
func c(_ name: String) -> String { colors[name] ?? "0xffffffff" }

var iconExact: [String: String] = [:]
var iconPrefix: [(String, String)] = []
func loadIcons() {
    let quoted = try! NSRegularExpression(pattern: #""([^"]*)"(\*)?"#)
    let result = try! NSRegularExpression(pattern: #"icon_result="([^"]*)""#)
    var pending: [(String, Bool)] = []
    for line in (readFile("\(configDir)/plugins/icon_map.sh") ?? "").split(separator: "\n") {
        let s = String(line)
        let ns = s as NSString
        if s.trimmingCharacters(in: .whitespaces).hasSuffix(")"), s.contains("\"") {
            pending = quoted.matches(in: s, range: NSRange(location: 0, length: ns.length)).map {
                (ns.substring(with: $0.range(at: 1)), $0.range(at: 2).location != NSNotFound)
            }
        } else if let m = result.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), !pending.isEmpty {
            let icon = ns.substring(with: m.range(at: 1))
            for (name, glob) in pending {
                if glob { iconPrefix.append((name, icon)) } else if iconExact[name] == nil { iconExact[name] = icon }
            }
            pending = []
        }
    }
}
func icon(for app: String) -> String {
    if let i = iconExact[app] { return i }
    for (p, i) in iconPrefix where app.hasPrefix(p) { return i }
    return ":default:"
}

// MARK: - Routes and power profile

var routes: [String: String] = [:]           // item -> plugin script ("" = native only)
var scriptHover: Set<String> = []            // items whose hover also goes to their script
func loadRoutes() {
    routes = [:]; scriptHover = []
    for line in (readFile("\(stateDir)/routes.tsv") ?? "").split(separator: "\n") {
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let item = f.first, !item.isEmpty else { continue }
        routes[item] = f.count > 1 ? f[1] : ""
        if f.count > 2, f[2] == "hover" { scriptHover.insert(item) }
    }
}
var cachedProfile: String?   // reset on "power" / "reload" (providers.sh writes the file first)
func profile() -> String {
    if let p = cachedProfile { return p }
    let p = (readFile("\(stateDir)/power") ?? "ac").trimmingCharacters(in: .whitespacesAndNewlines)
    cachedProfile = p
    return p
}
func anim() -> [String] {
    switch profile() {
    case "ac": return ["--animate", "tanh", "15"]
    case "battery": return ["--animate", "tanh", "8"]
    default: return []
    }
}

let debug = ProcessInfo.processInfo.environment["BARSD_DEBUG"] != nil
func log(_ msg: String) { FileHandle.standardError.write("\(Date().timeIntervalSince1970) \(msg)\n".data(using: .utf8)!) }

// MARK: - Scripts

signal(SIGCHLD, SIG_IGN)   // auto-reap spawned scripts
func spawnScript(_ item: String, _ env: [String: String]) {
    guard let script = routes[item], !script.isEmpty else { return }
    var e = ProcessInfo.processInfo.environment
    e["CONFIG_DIR"] = configDir
    e["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    for (k, v) in env { e[k] = v }
    let envp = e.map { strdup("\($0.key)=\($0.value)") } + [nil]
    let argv = [strdup(script), nil]
    var pid: pid_t = 0
    posix_spawn(&pid, script, nil, nil, argv, envp)
    envp.forEach { free($0) }; argv.forEach { free($0) }
}

// MARK: - Popup auto-close

var popupTimer: DispatchWorkItem?, popupTimerItem = ""   // main thread
func popupOpen() -> String {
    (readFile("\(stateDir)/popup_open") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}
func removeRows(_ item: String) -> [String] {
    item == "media" ? [] : ["--remove", "/^\(item.replacingOccurrences(of: ".", with: "\\."))\\.row\\./"]
}
func cancelPopupTimer() { popupTimer?.cancel(); popupTimer = nil }
func armPopup(_ item: String, after delay: Double) {
    cancelPopupTimer()
    popupTimerItem = item
    let work = DispatchWorkItem {
        let open = popupOpen() == item
        guard open || item == "toast" else { return }
        // rows only exist while a popup is open (lib.sh fill_popup)
        var cmd = open ? ["--set", item, "popup.drawing=off"] + removeRows(item) : []
        if item == "toast" { cmd += anim() + ["--set", "toast", "drawing=off"] }   // pill goes too
        sb(cmd)
        if open { try? FileManager.default.removeItem(atPath: "\(stateDir)/popup_open") }
    }
    popupTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
}

// MARK: - Hover

// Call mode (av.sh writes $STATE_DIR/call, then `bar_notify call ON=1|0`) and focus blocks
// (packet 05, `focus` below): badge pills and workspace marks turn grey (01 D6, 03 D1).
var callMode = FileManager.default.fileExists(atPath: "\(stateDir)/call")   // main thread; survives reloads
func alert(_ normal: String, quiet: String = "BADGE_QUIET") -> String {   // quiet in calls and focus
    c(callMode || focus != nil ? quiet : normal)
}
// A badge's colour when not hovered: quiet in calls and focus, and always for an app kept
// grey (snooze.tsv mode grey, 05 #38). badgeApps = the app drawn in badge.1…6 (updateBadges).
var badgeApps: [String] = [], greyApps = Set<String>()   // main thread
func badgeBase(_ app: String) -> String { greyApps.contains(app) ? c("BADGE_QUIET") : alert("BADGE_RED") }
func badgeBase(item: String) -> String {
    let i = Int(item.dropFirst("badge.".count)) ?? 0
    return badgeBase(badgeApps.indices.contains(i - 1) ? badgeApps[i - 1] : "")
}

func hover(_ item: String, _ on: Bool) {
    if item.hasPrefix("badge.") && !item.contains(".row.") {
        sb(anim() + ["--set", item, "background.color=\(on ? c("RED") : badgeBase(item: item))"])
    } else {
        let v = on ? "on" : "off"
        sb(anim() + ["--set", item, "icon.highlight=\(v)", "label.highlight=\(v)"])
    }
}

// MARK: - Clock and focus blocks (packet 05)

// plugins/focus.sh writes $STATE_DIR/focus = "start⇥end⇥source" (source manual; macos =
// a macOS Focus with end 0) and sends `bar_notify focus`. The clock shows a ring that
// fills in 8 steps plus the minutes left, redrawn on the minute timer (no fork). At the
// end (a one-shot wall-clock timer, re-armed on focus/wake/reload) barsd writes
// focus.done, removes focus, shows "· done" for 60 s and spawns focus.sh (focus_end).
struct FocusBlock { let start: Double, end: Double, source: String }
var focus: FocusBlock?   // main thread
var focusDoneUntil = 0.0
var focusEndTimer: DispatchWorkItem?, focusDoneTimer: DispatchWorkItem?
let focusFile = "\(stateDir)/focus"
let ringGlyphs = ["\u{F0130}"] + (0..<8).map { String(UnicodeScalar(0xF0A9E + $0)!) }   // outline, slice_1…8

func loadFocus() {
    focus = nil
    guard let s = readFile(focusFile) else { return }
    let f = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t").map(String.init)
    if f.count == 3, let a = Double(f[0]), let b = Double(f[1]),
       (f[2] == "manual" && b > a) || (f[2] == "macos" && b == 0) {
        focus = FocusBlock(start: a, end: b, source: f[2])
    } else {   // malformed: treat as off
        log("focus: malformed state file, removed")
        try? FileManager.default.removeItem(atPath: focusFile)
    }
}
// Re-read the file and (re)arm the end timer; a block that is due ends now.
func focusChanged(redraw: Bool = true) {
    loadFocus()
    focusEndTimer?.cancel(); focusEndTimer = nil
    if let f = focus {
        focusDoneUntil = 0
        if f.source == "manual" {
            let left = f.end - Date().timeIntervalSince1970
            if left <= 0.25 { finishFocus(f); return }
            let work = DispatchWorkItem { focusChanged() }   // re-reads: an extend may have landed
            focusEndTimer = work
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + left, execute: work)   // wall clock: fires on wake
        }
    }
    if redraw { renderClock(); updateBadges(force: true) }
}
func finishFocus(_ f: FocusBlock) {
    let now = Date().timeIntervalSince1970
    writeFile("\(stateDir)/focus.done", "\(Int(f.start))\t\(Int(f.end > 0 ? f.end : now))\t\(f.source)\n")
    try? FileManager.default.removeItem(atPath: focusFile)
    focus = nil
    focusDoneUntil = now + 60
    focusDoneTimer?.cancel()
    let done = DispatchWorkItem { focusDoneUntil = 0; renderClock() }
    focusDoneTimer = done
    DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: done)
    renderClock(); updateBadges(force: true)
    // rare: the digest (phase 3); while away (asleep, locked, or the card is due) the away
    // card carries it instead, and a short away period re-runs focus_end without AWAY
    var env = ["NAME": "clock", "SENDER": "focus_end"]
    if awaySince() != nil || awayTimer != nil { env["AWAY"] = "1"; awayFocusHeld = true }
    spawnScript("clock", env)
    if f.source == "manual" { macFocusCheck() }   // a macOS Focus still on: its window starts now
}

// MARK: - macOS Focus (packet 05 #41, D4 option A)

// While any macOS Focus is on (Do Not Disturb, Work, …) the bar acts as in a block: barsd
// writes focus = "<start>⇥0⇥macos" (moon + "· Focus", toasts held, badges grey); when it turns
// off, finishFocus (focus.done + the digest, or the away card's row while away). The source is
// ~/Library/DoNotDisturb/DB/Assertions.json: data[0].storeAssertionRecords = the active
// assertions (the key is absent when off). macOS replaces the file (new inode) on each toggle,
// so a vnode source on the directory (.write) sees it: no polling, no fork, 0.3 s debounce.
// A manual block wins (never overwritten); when it ends during a macOS Focus, a macos window
// starts there. barsd only reads the Focus state, never sets it (05 D5). The directory is
// TCC-protected: without Full Disk Access for sketchybar (barsd's responsible process) the open
// fails with EPERM. Then the state comes from sketchybar-events (a LaunchAgent that can be given
// Full Disk Access without sketchybar getting it, 05 D4 revised): it watches the same file and
// sends `bar_notify macos_focus STATE=on|off|unknown [SINCE=<epoch>]` at its start and on change
// (unknown = it can't read the file either). That pushed state takes over whenever barsd's own read
// fails, and macos_focus (state⇥since) keeps it across barsd restarts, so a reload during a Focus
// doesn't end the window before the agent re-sends. Nothing readable: treated as off, and
// focus_sync says why ("watch", or "watch (sketchybar-events)" when live; focus.sh shows its
// "Same rules" row only then), logged once per change.
// Tests: BARSD_DND_DB=<dir> watches a fixture dir instead (sketchybar --reload restores); for the
// agent route, SBEVENTS_DND_DB=<dir> on a terminal copy of sketchybar-events (see its main.swift).
let dndDir = ProcessInfo.processInfo.environment["BARSD_DND_DB"] ?? "\(home)/Library/DoNotDisturb/DB"
let focusSyncFile = "\(stateDir)/focus_sync"
let macFocusPushFile = "\(stateDir)/macos_focus"
var dndSource: DispatchSourceFileSystemObject?, dndCheck: DispatchWorkItem?   // main thread
var dndWatchError = ""   // why barsd's own watch is off
var macFocusPush = ""    // the agent's last STATE ("" = no report yet), and its SINCE
var macFocusPushSince: Double?
func focusSync(_ s: String) {   // the file keeps the last status across restarts: no log per reload
    guard readFile(focusSyncFile) != s + "\n" else { return }
    writeFile(focusSyncFile, s + "\n")
    if !s.hasPrefix("watch") { log("macos focus: \(s)") }
}

// nil = unreadable; since = the earliest active assertion's start (Unix epoch)
func macFocusState() -> (on: Bool, since: Double?)? {
    guard let d = FileManager.default.contents(atPath: "\(dndDir)/Assertions.json"),
          let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
          let data = j["data"] as? [Any] else { return nil }
    let recs = (data.first as? [String: Any])?["storeAssertionRecords"] as? [Any] ?? []
    let starts = recs.compactMap { (($0 as? [String: Any])?["assertionStartDateTimestamp"] as? NSNumber)?.doubleValue }
    return (!recs.isEmpty, starts.min().map { $0 + 978_307_200 })   // reference date (2001) -> Unix
}
// `bar_notify macos_focus STATE=on|off|unknown [SINCE=<epoch>]` from sketchybar-events
func macFocusPushed(_ state: String, since: Double?) {
    macFocusPush = ["on", "off"].contains(state) ? state : "unknown"
    macFocusPushSince = macFocusPush == "on" ? since : nil
    writeFile(macFocusPushFile, "\(macFocusPush)\t\(macFocusPushSince.map { String(Int($0)) } ?? "")\n")
    macFocusCheck()
}
func loadMacFocusPush() {
    let f = (readFile(macFocusPushFile) ?? "").trimmingCharacters(in: .newlines).split(separator: "\t", omittingEmptySubsequences: false)
    if let s = f.first, ["on", "off", "unknown"].contains(s) {
        macFocusPush = String(s); macFocusPushSince = f.count > 1 ? Double(f[1]) : nil
    }
}
func macFocusCheck() {
    var st = macFocusState(), sync = "watch"
    if st == nil || dndSource == nil {
        if macFocusPush == "on" || macFocusPush == "off" {
            st = (macFocusPush == "on", macFocusPushSince); sync = "watch (sketchybar-events)"
        } else {
            st = nil
            sync = "off (" + (dndSource != nil ? "\(dndDir)/Assertions.json unreadable or unparseable" : dndWatchError)
                + (macFocusPush.isEmpty ? "; no word from sketchybar-events yet"
                   : "; sketchybar-events can't read it either: give ~/.local/bin/sketchybar-events Full Disk Access") + ")"
        }
    }
    if dndSource != nil || !dndWatchError.isEmpty { focusSync(sync) }   // not before startMacFocusWatch
    let on = st?.on ?? false
    if debug { log("macos focus: \(on ? "on" : "off")") }
    loadFocus()
    if on, focus == nil {
        // not before the last finished window's end: its digest already listed those rows
        let now = Date().timeIntervalSince1970
        let last = readFile("\(stateDir)/focus.done").flatMap { s in s.split(separator: "\t").dropFirst().first.flatMap { Double($0) } } ?? 0
        writeFile(focusFile, "\(Int(min(now, max(st?.since ?? now, last))))\t0\tmacos\n")
        focusChanged()
    } else if !on, let f = focus, f.source == "macos" {
        finishFocus(f)
    }
}
func startMacFocusWatch() {
    let fd = open(dndDir, O_EVTONLY)
    guard fd >= 0 else {
        dndWatchError = "barsd cannot watch \(dndDir): \(String(cString: strerror(errno)))"
        macFocusCheck(); return   // the agent's state, or a macos window left from before ends
    }
    let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
    src.setEventHandler {
        dndCheck?.cancel()
        let work = DispatchWorkItem { dndCheck = nil; macFocusCheck() }
        dndCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    src.setCancelHandler { close(fd) }
    src.resume()
    dndSource = src
    macFocusCheck()
}

// MARK: - Away (packet 05 #40, D6)

// An away period is system sleep or a screen lock. It starts at system_will_sleep or
// com.apple.screenIsLocked: sleep_at = its epoch, gh.json is copied to gh.sleep.json (the
// GitHub diff's baseline); a lock before the sleep keeps the earlier start. It ends at
// system_woke unless the screen is still locked, else at com.apple.screenIsUnlocked. When it
// lasted >= AWAY_MIN (focus_rules.sh, default 900 s), barsd spawns plugins/away.sh 4 s later
// (gh.sh refetches on wake): SENDER=away SLEPT=<start> WOKE=<end>, FOCUS_END=1 when a block's
// digest was held back for it (finishFocus, AWAY=1). Distributed notifications
// and file reads only: no fork, no polling. Back within those 4 s and away again = one period.
let sleepAtFile = "\(stateDir)/sleep_at"
// tests: BARSD_LOCK_NOTE=<prefix> listens for <prefix>Locked/Unlocked instead (posting the real
// names would reach every app: chat presence, password managers)
let lockNote = ProcessInfo.processInfo.environment["BARSD_LOCK_NOTE"] ?? "com.apple.screenIs"
var awayMin = 900.0
var awayTimer: DispatchWorkItem?, awayPendingSince = 0.0, lockNoted = false   // main thread
var awayFocusHeld = false   // a block's focus_end ran with AWAY=1 during this away period
func loadAwayMin() {
    awayMin = 900
    for line in (readFile("\(configDir)/focus_rules.sh") ?? "").split(separator: "\n") {
        let l = line.trimmingCharacters(in: .whitespaces)
        guard l.hasPrefix("AWAY_MIN=") else { continue }
        if let v = Double(l.dropFirst(9).prefix { $0.isNumber }), v > 0 { awayMin = v }
    }
}
func screenLocked() -> Bool {
    lockNoted || ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false)
}
func awaySince() -> Double? {
    readFile(sleepAtFile).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
}
func awayBegin() {
    guard awaySince() == nil else { return }
    var at = Date().timeIntervalSince1970
    if let t = awayTimer {   // the card was due: keep that period and its GitHub baseline
        t.cancel(); awayTimer = nil; at = awayPendingSince
    } else {
        let gh = "\(stateDir)/gh.json", copy = "\(stateDir)/gh.sleep.json"
        try? FileManager.default.removeItem(atPath: copy)
        try? FileManager.default.copyItem(atPath: gh, toPath: copy)
    }
    writeFile(sleepAtFile, "\(Int(at))\n")
}
func awayEnd() {
    let since = awaySince()
    try? FileManager.default.removeItem(atPath: sleepAtFile)
    guard let at = since else { return }
    let now = Date().timeIntervalSince1970
    if now - at >= awayMin {
        awayPendingSince = at
        let work = DispatchWorkItem {
            awayTimer = nil
            let held = awayFocusHeld; awayFocusHeld = false   // FOCUS_END=1: the card's focus row
            spawnScript("barsd.events", ["NAME": "barsd.events", "SENDER": "away", "FOCUS_END": held ? "1" : "",
                                         "SLEPT": "\(Int(at))", "WOKE": "\(Int(now))"])
        }
        awayTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    } else if awayFocusHeld {   // a block ended in a short away: its own digest now
        awayFocusHeld = false
        spawnScript("clock", ["NAME": "clock", "SENDER": "focus_end"])
    }
}
func startAwayWatch() {
    loadAwayMin()
    if screenLocked() { awayBegin() }
    else { try? FileManager.default.removeItem(atPath: sleepAtFile) }   // stale: a missed wake
    let dnc = DistributedNotificationCenter.default()
    dnc.addObserver(forName: Notification.Name(lockNote + "Locked"), object: nil, queue: .main) { _ in
        if debug { log("away: locked") }
        lockNoted = true; awayBegin()
    }
    dnc.addObserver(forName: Notification.Name(lockNote + "Unlocked"), object: nil, queue: .main) { _ in
        if debug { log("away: unlocked") }
        lockNoted = false; awayEnd()
    }
}

let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "h:mm a"; return f }()
let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f }()
func renderClock() {
    let now = Date(), t = now.timeIntervalSince1970, time = timeFmt.string(from: now)
    var icon = "", color = c("WHITE"), pad = 4, label = time   // off: the plain clock (sketchybarrc defaults)
    if let f = focus {
        color = c("FOCUS_RING"); pad = 6
        if f.source == "macos" { icon = "\u{F0594}"; label = "\(time) · Focus" }
        else {
            icon = ringGlyphs[max(0, min(8, Int(floor((t - f.start) / (f.end - f.start) * 8))))]
            label = "\(time) · \(max(1, Int(ceil((f.end - t) / 60))))m"
        }
    } else if t < focusDoneUntil {
        icon = "\u{F0AA5}"; color = c("GREEN"); pad = 6; label = "\(time) · done"
    }
    if squeezeRing { label = time }   // squeeze rung "ring": the ring glyph alone shows progress
    sb(["--set", "clock", "icon=\(icon)", "icon.color=\(color)", "icon.padding_left=\(pad)", "label=\(label)",
        "--set", "date", "label=\(dateFmt.string(from: now))"])
    let shape = "\(label.count) \(icon.isEmpty) \(pad)"   // the clock's width changed: re-check the room
    if shape != lastClockShape { lastClockShape = shape; scheduleSqueeze(after: 0.3) }
}
var lastClockShape = ""
func updateClock() {
    renderClock()
    keepAwakeTick()
    mediaIdleCheck()
}
func scheduleClock() {
    let now = Date().timeIntervalSince1970
    let next = (floor(now / 60) + 1) * 60 + 0.05
    DispatchQueue.main.asyncAfter(deadline: .now() + (next - now)) { updateClock(); scheduleClock() }
}

// MARK: - Keep awake

// plugins/keepawake.sh writes "<pid>\t<end_epoch>" when it starts caffeinate.
// Runs on `bar_notify keepawake` and on the minute timer (so also at start and
// on wake): shows the time left on `keepawake` ("59m", "1h 20m"), or hides it and
// removes the file once caffeinate is gone. A caffeinate that outlived its end
// (the Mac slept through it) is killed.
var keepAwakeShown: String?   // last label sent ("" = hidden); skips no-op sends
func isCaffeinate(_ pid: pid_t) -> Bool {   // pids get reused: check the binary too
    guard pid > 0, kill(pid, 0) == 0 else { return false }
    var buf = [CChar](repeating: 0, count: 4096)   // PROC_PIDPATHINFO_MAXSIZE
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 && String(cString: buf) == "/usr/bin/caffeinate"
}
func keepAwakeTick() {
    let path = "\(stateDir)/keepawake"
    var label = ""
    if let s = readFile(path) {
        let f = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
        let pid = f.count == 2 ? pid_t(f[0]) ?? 0 : 0, end = f.count == 2 ? Int(f[1]) ?? 0 : 0
        // fractional now: a fresh 1-hour session reads "59m", not "1h"
        let left = Double(end) - Date().timeIntervalSince1970, alive = isCaffeinate(pid)
        if alive && left > 0 {
            let m = Int(left / 60)
            label = m < 1 ? "<1m" : m < 60 ? "\(m)m" : m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(m % 60)m"
        } else {
            if alive { kill(pid, SIGTERM) }
            unlink(path)
        }
    }
    guard label != keepAwakeShown else { return }
    keepAwakeShown = label
    sb(label.isEmpty ? ["--set", "keepawake", "drawing=off"] : ["--set", "keepawake", "drawing=on", "label=\(label)"])
}

// MARK: - Volume

// Scrolling over volume or media steps the default output in-process: no
// volume.sh, no osascript per wheel tick. ±5 %, ±1 % with ⌥ (the device may
// round to its own steps). volume_change also fires on a mute toggle, so it
// re-reads both. Not settable (some docks/HDMI): the label stays as it is.
// A set that moves the level blocks ~70 ms on a USB headset (reads take 0.5 ms),
// so CoreAudio runs on audioQueue, and ticks that arrive meanwhile add up into
// one step instead of stalling the Mach receive loop.
let audioQueue = DispatchQueue(label: "barsd.audio", qos: .userInteractive)
var volumeShown: VolumeState?                 // main thread; skips no-op sends
var headphones = false, headphonesShown = false   // main thread; the default output's name matches
var pendingDelta = 0, audioBusy = false       // main thread
var lastStep = (at: 0.0, sign: 0)
func renderVolume(_ s: VolumeState?) {
    guard let s = s, s != volumeShown || headphones != headphonesShown else { return }
    volumeShown = s; headphonesShown = headphones
    let v = s.volume
    let icon = s.muted || v == 0 ? "󰖁" : headphones ? "󰋋" : v >= 60 ? "󰕾" : v >= 30 ? "󰖀" : "󰕿"
    sb(anim() + ["--set", "volume", "icon=\(icon)", "label=\(s.muted ? "muted" : "\(v)%")",
                 "label.color=\(c(s.muted ? "RED" : "WHITE"))", "--set", "volume.slider", "slider.percentage=\(v)"])
}
func scrollVolume(_ env: [String: String]) {
    guard let d = Double(env["SCROLL_DELTA"] ?? ""), d != 0 else { return }
    let sign = d > 0 ? 1 : -1, now = CFAbsoluteTimeGetCurrent()
    // a trackpad swipe sends a burst of events: one step per 40 ms per direction
    if sign == lastStep.sign && now - lastStep.at < 0.04 { return }
    lastStep = (now, sign)
    let alt = env["MODIFIER"] == "alt" || NSEvent.modifierFlags.contains(.option)
    pendingDelta += sign * (alt ? 1 : 5)
    if debug { log("volume delta=\(d) mod=\(env["MODIFIER"] ?? "-") alt=\(alt) pending=\(pendingDelta) busy=\(audioBusy)") }
    flushVolume()
}
func flushVolume() {
    guard !audioBusy, pendingDelta != 0 else { return }
    let delta = pendingDelta
    pendingDelta = 0; audioBusy = true
    audioQueue.async {
        let t0 = CFAbsoluteTimeGetCurrent(), s = stepOutputVolume(delta)
        if debug { log("volume step \(delta) -> \(s?.line ?? "not settable") in \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms") }
        DispatchQueue.main.async { audioBusy = false; renderVolume(s); flushVolume() }
    }
}
// Same pattern as volume.sh. SketchyBar fires volume_change on a default-output
// switch too, so the name (one property read, no device list) is re-read there.
func isHeadphones(_ name: String) -> Bool {
    name.range(of: "Shokz|AirPods|Headphones|BlackShark", options: [.regularExpression, .caseInsensitive]) != nil
}
func volumeChanged() {
    audioQueue.async {
        let s = readVolume(), hp = defaultOutputDevice().flatMap(deviceName).map(isHeadphones) ?? false
        DispatchQueue.main.async { headphones = hp; renderVolume(s) }
    }
}

// MARK: - Mic mute (av.mic)

// Clicking av.mic runs av.sh, which toggles the default input's mute with
// SwitchAudioSource (D5) and sends `bar_notify mic`. barsd watches the default
// input and its mute property on audioQueue: while muted, the mute follows the
// default input (a new default gets muted, the old one unmuted), so a headset
// plugged in mid-call can't go live. `mic_muted` (the default input's name)
// exists while the default input is muted, for later packets. av.mic shows while an app records
// (av_update MIC=on) or while muted: grey mic-off icon and a red "muted".
let micMutedPath = "\(stateDir)/mic_muted"
var micWatched = AudioObjectID(kAudioObjectUnknown)   // audioQueue: the device whose mute we watch
var micWanted = false                                 // audioQueue: the mute follows the default
var micInUse = false, micMuted = false                // main thread
var micShown: (drawn: Bool, muted: Bool)?             // main thread
let micMuteChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
    audioQueue.async { micSync(deviceChange: false) }; return noErr
}
let micDefaultChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
    audioQueue.async { micSync(deviceChange: true) }; return noErr
}
// audioQueue. deviceChange: re-apply the wanted mute to a new default input;
// otherwise (mute changed, bar_notify mic, startup) adopt the default's mute.
func micSync(deviceChange: Bool) {
    let dev = defaultInputDevice() ?? AudioObjectID(kAudioObjectUnknown), old = micWatched
    if dev != old {
        if old != kAudioObjectUnknown { watchInputMute(old, micMuteChanged, on: false) }
        if dev != kAudioObjectUnknown { watchInputMute(dev, micMuteChanged, on: true) }
        micWatched = dev
        if deviceChange && micWanted {
            if dev != kAudioObjectUnknown { setInputMute(dev, true) }
            if old != kAudioObjectUnknown && inputMuted(old) == true { setInputMute(old, false) }
        }
    }
    let muted = inputMuted(dev) ?? false
    // a new default with no mute control keeps the wish for the next device
    if !(deviceChange && micWanted) { micWanted = muted }
    if muted { writeFile(micMutedPath, "\(deviceName(dev) ?? "")\n") }
    else { try? FileManager.default.removeItem(atPath: micMutedPath) }
    if debug { log("mic dev=\(dev) changed=\(deviceChange) muted=\(muted) wanted=\(micWanted)") }
    DispatchQueue.main.async { micMuted = muted; renderMic() }
}
func renderMic() {
    let drawn = micInUse || micMuted
    if let s = micShown, s.drawn == drawn, s.muted == micMuted { return }
    micShown = (drawn, micMuted)
    let d = "drawing=\(drawn ? "on" : "off")"
    if micMuted {
        sb(["--set", "av.mic", d, "icon=󰍭", "icon.color=\(c("GREY"))", "label=muted",
            "label.color=\(c("RED"))", "label.drawing=on"])
    } else {
        sb(["--set", "av.mic", d, "icon=󰍬", "icon.color=\(c("RED"))", "label.drawing=off"])
    }
}
func startAudioWatch() {
    audioQueue.async {
        _ = readVolume()   // the first CoreAudio call sets up the HAL (~50 ms)
        watchSystem(defaultInputAddress, micDefaultChanged)
        let inUse = inputInUse()
        DispatchQueue.main.async { micInUse = inUse }
        micSync(deviceChange: false)
        DispatchQueue.main.async { volumeChanged() }
    }
}

// MARK: - Media

// plugins/media_stream.sh writes `media`: title artist album playing bundle
// elapsed duration timestamp, separated by \x1f (timestamp = when elapsed was
// sampled, ISO UTC). `bar_notify media` (media.sh, around opening the popup)
// renders media.time and the media.seek bar, then ticks once per second of
// playback (every 5 s in Low Power Mode) while `popup_open` says media; the
// ticker stops itself once the popup is closed. SEEK=<s> (a click on the seek
// bar) holds that position until the stream reports the jump, so a tick in
// between doesn't snap the knob back. The minute timer hides the island after
// 10 min paused; media_stream.sh shows it again on the next stream event.
struct MediaState { var title = "", playing = false, elapsed = 0.0, duration = 0.0, stamp: Date? }
let isoFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
}()
let isoPlain = ISO8601DateFormatter()
let mediaPath = "\(stateDir)/media"
func mediaMtime() -> Double {
    var st = stat()
    return stat(mediaPath, &st) == 0 ? Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 : 0
}
func readMedia() -> MediaState? {
    guard let s = readFile(mediaPath) else { return nil }
    let f = s.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
    guard f.count >= 8 else { return nil }
    return MediaState(title: f[0], playing: f[3] == "true", elapsed: Double(f[5]) ?? 0, duration: Double(f[6]) ?? 0,
                      stamp: isoFrac.date(from: f[7]) ?? isoPlain.date(from: f[7]))
}
func clockStr(_ t: Double) -> String {
    let s = Int(t)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
var mediaGen = 0                                   // bumps on every start; stale ticks drop out
var mediaShown = "", mediaStacked: Bool?           // last sent; skips no-op sends
var seekHold: (pos: Double, at: Date, mtime: Double)?
func startMediaTicker(seek: Double?) {
    if let p = seek { seekHold = (p, Date(), mediaMtime()) }
    mediaGen += 1
    mediaTick(mediaGen, first: true)
}
func mediaTick(_ gen: Int, first: Bool = false) {
    guard gen == mediaGen, let m = readMedia() else { return }
    let open = popupOpen() == "media"
    if !open && !first { if debug { log("media ticker stopped") }; return }
    var pos = m.elapsed, now = Date()
    if m.playing, let t = m.stamp { pos += now.timeIntervalSince(t) }
    if let h = seekHold {
        if h.mtime == mediaMtime() && now.timeIntervalSince(h.at) < 5 {
            pos = h.pos + (m.playing ? now.timeIntervalSince(h.at) : 0)
        } else { seekHold = nil }
    }
    let hasDur = m.duration > 0
    pos = min(max(pos, 0), max(m.duration, 0))
    var cmd: [String] = []
    if hasDur != mediaStacked {   // no duration (live streams): no seek bar, title centred again
        mediaStacked = hasDur
        cmd += ["--set", "media.seek", "drawing=\(hasDur ? "on" : "off")",
                "--set", "media.info", "width=\(hasDur ? "0" : "dynamic")", "y_offset=\(hasDur ? 8 : 0)"]
    }
    let state = hasDur ? "\(clockStr(pos)) / \(clockStr(m.duration))\t\(Int(pos / m.duration * 100))" : ""
    if state != mediaShown {
        mediaShown = state
        let f = state.split(separator: "\t").map(String.init)
        cmd += hasDur ? ["--set", "media.time", "drawing=on", "label=\(f[0])", "--set", "media.seek", "slider.percentage=\(f[1])"]
                      : ["--set", "media.time", "drawing=off"]
    }
    if debug { log("media tick open=\(open) pos=\(String(format: "%.2f", pos)) playing=\(m.playing) send=\(!cmd.isEmpty)") }
    sb(cmd)
    guard open else { return }
    // next tick just after the position's next whole second, so the clock never skips or repeats
    let next = profile() == "lowpower" ? 5.0 : m.playing && hasDur ? 1.02 - pos.truncatingRemainder(dividingBy: 1) : 1.0
    DispatchQueue.main.asyncAfter(deadline: .now() + next) { mediaTick(gen) }
}

// Minute timer: hide the island once a track has sat paused for 10 min. Any
// new stream event (the file changes) restarts the count, since media_stream.sh
// shows the island again on every event.
var pausedSince: Date?, pausedMtime = 0.0, mediaHidden = false
func mediaIdleCheck() {
    guard let m = readMedia(), !m.title.isEmpty, !m.playing else { pausedSince = nil; mediaHidden = false; return }
    let mt = mediaMtime()
    if pausedSince == nil || mt != pausedMtime { pausedSince = Date(); pausedMtime = mt; mediaHidden = false }
    guard !mediaHidden, Date().timeIntervalSince(pausedSince!) >= 600, popupOpen() != "media",
          !FileManager.default.fileExists(atPath: "\(stateDir)/call.paused_media") else { return }   // "paused for the call" stays
    mediaHidden = true
    if debug { log("media paused 10 min: hiding") }
    sb(anim() + ["--set", "media", "drawing=off", "popup.drawing=off"])
}

// MARK: - Front app + last seen

var seen: [String: Int] = [:]
func frontApp(_ name: String) {
    guard !name.isEmpty else { return }
    if ackBadges(where: { t, _ in t == name }) { renderCached() }   // 21: the app is frontmost
    sb(["--set", "front_app", "label=\(name)"])
    seen[name] = Int(Date().timeIntervalSince1970)
    writeFile("\(stateDir)/seen.tsv", seen.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n") + "\n")
}

// MARK: - Dock badges

func axValue(_ e: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success ? v : nil
}
// Snooze (05 #38): badges.sh writes snooze.tsv = app⇥mode⇥count⇥until (mode hide | grey,
// grey has until 0; count empty = "just snoozed"), then `bar_notify snooze`. Read on every
// poll (tiny, no fork). hide: the badge is skipped (the rest shift left) until `until`, or
// until its raw count grows past the stored one: then the line goes and the badge comes
// back with a $RED border for 3 s. An empty count takes the current raw label ("0" when
// the app has no badge, so any badge is new). Kept-grey and hidden apps mark no workspace.
let snoozeFile = "\(stateDir)/snooze.tsv"
var badgeFlash: [String: Int] = [:]   // app -> flash generation while its border shows (main thread)
func grew(_ raw: String, over stored: String) -> Bool {
    if let n = Int(raw), let m = Int(stored) { return n > m }
    return raw != stored   // "•" and friends: any change counts as new
}
var lastBadges = "-"
func updateBadges(force: Bool = false) {
    guard AXIsProcessTrusted(),
          let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
    else { return }
    var found: [(String, String, String)] = [], raws: [String] = []
    let root = AXUIElementCreateApplication(dock.processIdentifier)
    for list in axValue(root, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        for item in axValue(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            guard let label = axValue(item, "AXStatusLabel") as? String, !label.isEmpty,
                  let title = axValue(item, kAXTitleAttribute) as? String else { continue }
            let bundle = (axValue(item, kAXURLAttribute) as? URL).flatMap { Bundle(url: $0)?.bundleIdentifier } ?? ""
            var l = label
            if let n = Int(label), n > 9999 { l = "\(n / 1000)k" }
            found.append((title, l, bundle)); raws.append(label)
        }
    }
    let now = Int(Date().timeIntervalSince1970)
    let lines = (readFile(snoozeFile) ?? "").split(separator: "\n").map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    var sn = lines.filter { $0.count == 4 && !$0[0].isEmpty && ($0[1] == "grey" || ($0[1] == "hide" && (Int($0[3]) ?? 0) > now)) }
    var snChanged = sn.count != lines.count   // expired or malformed lines go
    var drawn: [(String, String, String)] = [], quiet = Set<String>(), grey = Set<String>()
    for (b, raw) in zip(found, raws) {
        if let i = sn.firstIndex(where: { $0[0] == b.0 }) {
            if sn[i][1] == "grey" { grey.insert(b.0); quiet.insert(b.0) }
            else if sn[i][2].isEmpty { sn[i][2] = raw; snChanged = true; quiet.insert(b.0); continue }
            else if grew(raw, over: sn[i][2]) {
                sn.remove(at: i); snChanged = true
                let g = (badgeFlash[b.0] ?? 0) + 1
                badgeFlash[b.0] = g
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    guard badgeFlash[b.0] == g else { return }
                    badgeFlash[b.0] = nil
                    if let j = badgeApps.firstIndex(of: b.0) { sb(["--set", "badge.\(j + 1)", "background.border_width=0"]) }
                }
            } else { quiet.insert(b.0); continue }
        }
        drawn.append(b)
    }
    for i in sn.indices where sn[i][1] == "hide" && sn[i][2].isEmpty { sn[i][2] = "0"; snChanged = true }
    if snChanged {
        if sn.isEmpty { try? FileManager.default.removeItem(atPath: snoozeFile) }
        else { writeFile(snoozeFile, sn.map { $0.joined(separator: "\t") + "\n" }.joined()) }
    }
    greyApps = grey
    let sig = found.map { "\($0.0)|\($0.1)" }.joined(separator: ",") + "#"
        + drawn.map { "\($0.0)|\(badgeBase($0.0))|\(badgeFlash[$0.0] != nil)" }.joined(separator: ",")
    guard force || sig != lastBadges else { return }
    lastBadges = sig
    setBadges(found, quiet: quiet)
    badgeApps = drawn.prefix(6).map { $0.0 }
    var cmd = anim()
    for i in 1...6 {
        if i <= drawn.count {
            let (app, label, bundle) = drawn[i - 1]
            writeFile("\(stateDir)/badge.\(i)", "\(app)\t\(label)\t\(bundle)\n")
            cmd += ["--set", "badge.\(i)", "drawing=on", "icon=\(icon(for: app))", "label=\(label)",
                    "background.color=\(badgeBase(app))", "background.border_color=\(c("RED"))",
                    "background.border_width=\(badgeFlash[app] != nil ? 2 : 0)"]
        } else {
            cmd += ["--set", "badge.\(i)", "drawing=off"]
        }
    }
    sb(cmd)
    renderCached()   // workspace marks follow the badge set (and call mode, via force)
    scheduleSqueeze(after: 0.6)   // after the pills' animation
}
var badgeTimer: Timer?
var badgeInterval = 0.0
func scheduleBadges() {
    let interval: Double = ["ac": 3, "battery": 10][profile()] ?? 30
    guard interval != badgeInterval else { return }
    badgeInterval = interval
    badgeTimer?.invalidate()
    badgeTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
        updateBadges(); scheduleBadges()
        scheduleSqueeze(after: 0)   // also catches widths nothing tells us about (bella, media, meeting)
    }
}

// MARK: - Workspace marks (21; packet 04's waiting-pane marker is another source)

// A mark turns a workspace's number $RED (grey in call mode); applyRift colours
// the number of every marked workspace that isn't focused. Sources add the
// numbers they mark in wsMarks, which runs once per render. The quiet colour is
// GREY, not BADGE_QUIET: that one is a pill fill and as text it disappears.
func markColor() -> String { alert("RED", quiet: "GREY") }
func wsMarks(_ ws: [[String: Any]]) -> Set<Int> { badgeMarks(ws) }

// Badge source: N is marked while one of its windows belongs to an app with a
// Dock badge whose value isn't acknowledged. Focusing N or bringing the app to
// the front acknowledges the value; a new value unacknowledges it (a count
// that only went down stays acknowledged). Keyed by bundle id, or by the Dock
// title when the badge has none.
var badgeList: [(title: String, label: String, bundle: String)] = []   // main thread, from updateBadges
var badgeByBundle: [String: String] = [:], badgeByName: [String: String] = [:]
let ackFile = "\(stateDir)/badge_ack.tsv"   // key⇥label; survives barsd restarts (every reload)
var ack: [String: String] = {
    var a: [String: String] = [:]
    for l in (readFile(ackFile) ?? "").split(separator: "\n") {
        let p = l.split(separator: "\t", maxSplits: 1)
        if p.count == 2 { a[String(p[0])] = String(p[1]) }
    }
    return a
}()
func saveAck() { writeFile(ackFile, ack.map { "\($0.key)\t\($0.value)\n" }.joined()) }
// quiet = Dock titles that are snoozed or kept grey (05 #38): they keep their acks but mark
// no workspace and add no "· N unread" to peek rows (badgeKey only sees badgeByBundle/ByName).
func setBadges(_ found: [(String, String, String)], quiet: Set<String> = []) {
    badgeList = found.map { ($0.0, $0.1, $0.2) }
    badgeByBundle = [:]; badgeByName = [:]
    var all: [String: String] = [:]
    for b in badgeList {
        all[b.bundle.isEmpty ? b.title : b.bundle] = b.label
        guard !quiet.contains(b.title) else { continue }
        if b.bundle.isEmpty { badgeByName[b.title] = b.label } else { badgeByBundle[b.bundle] = b.label }
    }
    var next: [String: String] = [:]
    for (k, a) in ack {
        guard let cur = all[k] else { continue }   // badge gone: forget
        if let n = Int(cur), let m = Int(a), n < m { next[k] = cur } else { next[k] = a }
    }
    if next != ack { ack = next; saveAck() }
}
func badgeKey(_ win: [String: Any]) -> (key: String, label: String)? {
    if let b = win["bundle_id"] as? String, let l = badgeByBundle[b] { return (b, l) }
    if let a = win["app_name"] as? String, let l = badgeByName[a] { return (a, l) }
    return nil
}
// Acknowledge every badge matching (title, key); true when something changed.
func ackBadges(where match: (String, String) -> Bool) -> Bool {
    var changed = false
    for b in badgeList {
        let k = b.bundle.isEmpty ? b.title : b.bundle
        if match(b.title, k) && ack[k] != b.label { ack[k] = b.label; changed = true }
    }
    if changed { saveAck() }
    return changed
}
func badgeMarks(_ ws: [[String: Any]]) -> Set<Int> {
    guard !badgeList.isEmpty else { return [] }
    let here = Set(ws.filter { $0["is_focused"] as? Bool == true }.flatMap(windows).compactMap { badgeKey($0)?.key })
    if !here.isEmpty { _ = ackBadges { _, k in here.contains(k) } }
    var marks = Set<Int>()
    for w in ws where w["is_focused"] as? Bool != true {
        if windows(w).contains(where: { badgeKey($0).map { ack[$0.key] != $0.label } ?? false }) { marks.insert(wsNumber(w)) }
    }
    return marks
}
// Re-render the workspaces from the last query (no rift-cli), e.g. when the badge set changes.
func renderCached() { if !lastWs.isEmpty { applyRift(lastWs, lastMode) } }

// MARK: - Rift workspaces + rift_state

var displayIds: [String: Int] = [:]          // display UUID -> SketchyBar arrangement id
// SketchyBar numbers displays by their position in SLSCopyManagedDisplays
// (display.c: display_arrangement), so ask SkyLight directly: no query, no race.
@_silgen_name("SLSMainConnectionID") func SLSMainConnectionID() -> Int32
@_silgen_name("SLSCopyManagedDisplays") func SLSCopyManagedDisplays(_ cid: Int32) -> CFArray?
func refreshDisplays() {
    guard let arr = SLSCopyManagedDisplays(SLSMainConnectionID()) as? [String] else { return }
    var m: [String: Int] = [:]
    for (i, uuid) in arr.enumerated() { m[uuid.uppercased()] = i + 1 }
    if !m.isEmpty { displayIds = m }
}

// Display change: plugging in a monitor makes macOS + Rift reconcile every
// window (10-30s). Meanwhile rift_state shows "displays…" and we poll Rift
// until it reports the same display set as SkyLight twice in a row (or a few
// stable reads, e.g. while mirroring), then re-sync workspaces and badges.
var settling = false, settleKey = "", settleStable = 0
var settleDeadline = Date(), settleTimer: Timer?, settleBusy = false
func beginSettle() {
    settleStable = 0; settleKey = ""; settleDeadline = Date() + 45
    if !settling {
        settling = true
        sb(["--set", "rift_state", "icon=󰍺", "icon.color=\(c("ORANGE"))", "label=displays…", "label.color=\(c("ORANGE"))"])
    }
    if settleTimer == nil {
        settleTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in settleTick() }
    }
}
func settleTick() {
    guard !settleBusy else { return }
    if Date() > settleDeadline { endSettle(); return }
    settleBusy = true
    DispatchQueue.global().async {
        let out = run(riftCli, ["query", "displays"], timeout: 3)
        let ds = (try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [[String: Any]]) ?? []
        let rift = ds.compactMap { ($0["uuid"] as? String)?.uppercased() }.sorted()
        let key = ds.map { "\($0["uuid"] ?? "")@\(($0["frame"] as? [String: Any])?.description ?? "")" }.sorted().joined(separator: "|")
        DispatchQueue.main.async {
            settleBusy = false
            guard settling, !rift.isEmpty else { return }
            refreshDisplays()
            settleStable = key == settleKey ? settleStable + 1 : 0
            settleKey = key
            if (settleStable >= 1 && rift == displayIds.keys.sorted()) || settleStable >= 4 { endSettle() }
        }
    }
}
func endSettle() {
    settling = false
    settleTimer?.invalidate(); settleTimer = nil
    refreshDisplays(); scheduleRift(); updateBadges(force: true); scheduleSqueeze(after: 0.6)
}

let riftQueue = DispatchQueue(label: "rift")
var riftPending = false, riftRunning = false, lastRiftRender = Date.distantPast
func scheduleRift() {
    riftPending = true
    guard !riftRunning else { return }
    // While displays settle Rift is busy reconciling and every window churns:
    // query it at most once a second instead of after every event.
    let wait = settling ? max(0.02, 1 - Date().timeIntervalSince(lastRiftRender)) : 0.02
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { renderRift() }
}
func renderRift() {
    guard riftPending, !riftRunning else { return }
    riftPending = false; riftRunning = true; lastRiftRender = Date()
    riftQueue.async {
        // both queries in parallel (~20ms instead of ~40ms)
        var wsOut = "", modeOut = ""
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { wsOut = run(riftCli, ["query", "workspaces"], timeout: 5) }
        DispatchQueue.global().async(group: group) { modeOut = run(riftCli, ["query", "binding-mode"], timeout: 5) }
        group.wait()
        let mode = modeOut.trimmingCharacters(in: CharacterSet(charactersIn: "\"\n "))
        DispatchQueue.main.async {
            if let ws = try? JSONSerialization.jsonObject(with: Data(wsOut.utf8)) as? [[String: Any]] {
                if displayIds.isEmpty { refreshDisplays() }
                applyRift(ws, mode)
            }
            riftRunning = false
            if riftPending { scheduleRift() }
        }
    }
}
// Workspace label: one icon per app with a superscript window count (k >= 2),
// at most 4 apps, then " +R". The app font has no superscripts (CoreText falls
// back), and its ASCII digits are blank glyphs, so R uses math sans-serif bold
// digits (U+1D7EC...), which also come from fallback.
let superDigits = ["", "", "\u{B2}", "\u{B3}", "\u{2074}", "\u{2075}", "\u{2076}", "\u{2077}", "\u{2078}", "\u{2079}"]
func superscript(_ k: Int) -> String { k > 9 ? "\u{2079}\u{207A}" : k < 0 ? "" : superDigits[k] }
func boldDigits(_ n: Int) -> String {
    String(String.UnicodeScalarView(String(n).unicodeScalars.compactMap { Unicode.Scalar($0.value - 0x30 + 0x1D7EC) }))
}
func wsLabel(_ apps: [(name: String, n: Int)], cap: Int = 4) -> String {
    var s = "", gap = ""
    for a in apps.prefix(cap) {
        s += gap + icon(for: a.name) + superscript(a.n)
        gap = a.n > 1 ? "  " : " "   // a count hugs the next icon; widen that gap
    }
    if apps.count > cap { s += gap + "+" + boldDigits(apps.count - cap) }
    return s
}
func applyRift(_ ws: [[String: Any]], _ mode: String) {
    var cmd = anim()
    var seenWs = Set<Int>()
    let marks = wsMarks(ws)
    for w in ws {
        guard let index = w["index"] as? Int else { continue }
        let n = index + 1
        seenWs.insert(n)
        let focused = w["is_focused"] as? Bool ?? false
        let active = w["is_active"] as? Bool ?? false
        let count = w["window_count"] as? Int ?? 0
        let disp = displayIds[(w["display_uuid"] as? String ?? "").uppercased()] ?? 1
        var apps: [(name: String, n: Int)] = []   // first-seen order, windows per app
        for win in w["windows"] as? [[String: Any]] ?? [] {
            guard let a = win["app_name"] as? String else { continue }
            if let i = apps.firstIndex(where: { $0.name == a }) { apps[i].n += 1 } else { apps.append((a, 1)) }
        }
        var col = count > 0 ? c("WHITE") : c("GREY")
        var bg = "0x00ffffff"
        if focused {
            bg = count > 0 ? c("WS_FOCUSED_BG") : c("WS_FOCUSED_EMPTY_BG")
            if count > 0 { col = c("DARK") }
        } else if active {
            bg = count > 0 ? c("WS_VISIBLE_BG") : c("WS_VISIBLE_EMPTY_BG")
        }
        // Show a workspace only while it has windows, or while it is the one on
        // screen (so jumping to an empty one with Cmd+N shows where you are).
        let draw = (count > 0 || focused || active) ? "on" : "off"
        let icons = wsLabel(apps)
        // HOVER is the focused pill's fill: hovering it (now common, to peek) would blank its text
        let hl = focused && count > 0 ? col : c("HOVER")
        cmd += ["--set", "rift.ws.\(n)", "drawing=\(draw)", "display=\(disp)", "background.drawing=on",
                "background.color=\(bg)", "icon.color=\(marks.contains(n) && !focused ? markColor() : col)",
                "icon.highlight_color=\(hl)", "label.highlight_color=\(hl)"]
        cmd += icons.isEmpty ? ["label=", "label.drawing=off"]
                             : ["label=\(icons)", "label.drawing=on", "label.color=\(col)"]
    }
    for n in 1...9 where !seenWs.contains(n) { cmd += ["--set", "rift.ws.\(n)", "drawing=off"] }

    // rift_state: layout of the focused (or first visible) workspace, floating, mode
    let f = shownWs(ws)
    let layout = f?["layout_mode"] as? String ?? "bsp"
    let floating = (f?["windows"] as? [[String: Any]] ?? []).first { $0["is_focused"] as? Bool == true }?["is_floating"] as? Bool ?? false
    var sicon = layoutIcon(layout)
    var slabel = layout, scol = c("WHITE")
    if floating { sicon = "󰖲"; slabel = "float" }
    if !mode.isEmpty && mode != "default" { slabel = mode; scol = c("ORANGE") }
    if let o = layoutOverride, o.until > CFAbsoluteTimeGetCurrent() { sicon = layoutIcon(o.mode); slabel = o.mode }   // 24
    if settling { sicon = "󰍺"; slabel = "displays…"; scol = c("ORANGE") }
    cmd += ["--set", "rift_state", "icon=\(sicon)", "icon.color=\(scol)", "label=\(slabel)", "label.color=\(scol)"]
    sb(cmd)
    lastWs = ws; lastMode = mode; lastWsAt = Date()
    logFocus(ws)
    refreshPeek()
}

// MARK: - Workspace gestures (scroll, left/right click on rift.ws.N)

// The last query, so gestures (and later the peek) never call rift-cli to look.
var lastWs: [[String: Any]] = [], lastMode = "", lastWsAt = Date.distantPast   // main thread
struct WinId: Hashable {
    let pid: Int, idx: Int
    var arg: String { "\(idx)" }   // move-window takes the bare idx (its JSON form is rejected, rift-cli 0.8.6)
}
func winId(_ w: [String: Any]) -> WinId? {
    guard let id = w["id"] as? [String: Any], let pid = id["pid"] as? Int, let idx = id["idx"] as? Int else { return nil }
    return WinId(pid: pid, idx: idx)
}
func windows(_ w: [String: Any]) -> [[String: Any]] { w["windows"] as? [[String: Any]] ?? [] }
func wsNumber(_ w: [String: Any]) -> Int { (w["index"] as? Int ?? -9) + 1 }

// Focus log (D3): with focus-follows-mouse the trip to the bar crosses windows
// and steals focus, so a right-click sends the newest window that kept focus
// for >= 700 ms. nil = focus on an empty workspace (then nothing is sent).
var focusLog: [(id: WinId?, since: Double)] = []   // main thread, last 8
func logFocus(_ ws: [[String: Any]]) {
    let f = ws.first { $0["is_focused"] as? Bool == true }
    let id = f.flatMap { windows($0).first { $0["is_focused"] as? Bool == true } }.flatMap(winId)
    if let last = focusLog.last, last.id == id { return }
    focusLog.append((id, CFAbsoluteTimeGetCurrent()))
    if focusLog.count > 8 { focusLog.removeFirst(focusLog.count - 8) }
}
func sendTarget() -> WinId? {
    let alive = Set(lastWs.flatMap { windows($0).compactMap(winId) })
    var until = CFAbsoluteTimeGetCurrent()
    for e in focusLog.reversed() {
        defer { until = e.since }
        guard until - e.since >= 0.7 else { continue }
        if e.id == nil { return nil }
        if alive.contains(e.id!) { return e.id }
    }
    return focusLog.last?.id.flatMap { alive.contains($0) ? $0 : nil }   // fallback: the current one
}

// Cursor hold (port of ~/.config/rift/cursor-hold.swift, in-process): Rift's
// mouse_follows_focus warps the pointer to the newly focused window on every
// switch, which would pull it off the bar after one scroll notch. Sample every
// 5 ms and undo jumps > 150 pt; then a mouse-moved event at the final spot lets
// focus-follows-mouse act on what is really under the pointer. A second hold
// while one runs only extends it.
let holdQueue = DispatchQueue(label: "barsd.hold", qos: .userInteractive)
let holdLock = NSLock()
var holdUntil = 0.0, holding = false   // holdLock
func mouseLocation() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
func warpCursor(_ p: CGPoint) { CGWarpMouseCursorPosition(p); CGAssociateMouseAndMouseCursorPosition(1) }
func holdCursor(ms: Double) {
    holdLock.lock()
    holdUntil = max(holdUntil, CFAbsoluteTimeGetCurrent() + ms / 1000)
    let start = !holding; holding = true
    holdLock.unlock()
    guard start else { return }
    var held = mouseLocation()   // before rift-cli runs, so the warp can't win the race
    holdQueue.async {
        while true {
            usleep(5000)
            holdLock.lock()
            let done = CFAbsoluteTimeGetCurrent() >= holdUntil
            if done { holding = false }
            holdLock.unlock()
            if done { break }
            let now = mouseLocation()
            if hypot(now.x - held.x, now.y - held.y) > 150 { warpCursor(held) } else { held = now }
        }
        warpCursor(held)
        // Preflight never prompts; without post-event access just skip the nudge.
        if CGPreflightPostEventAccess() {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: held, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
    }
}

// One serial queue keeps scroll steps in order; rift-cli can hang while
// displays settle, hence the timeout.
let gestureQueue = DispatchQueue(label: "barsd.gesture", qos: .userInteractive)
func rift(_ args: [String], then: (() -> Void)? = nil) {
    gestureQueue.async {
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = run(riftCli, args, timeout: 3)
        if debug { log("rift-cli \(args.joined(separator: " ")) \(Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)) ms") }
        if let then = then { DispatchQueue.main.async(execute: then) }
    }
}
func switchWorkspace(_ n: Int) {
    holdCursor(ms: 400)
    rift(["execute", "workspace", "switch", "\(n - 1)"])
}

// 18 · Scroll: one step per event, then 250 ms deaf; steps through the drawn
// workspaces of the hovered item's display only and stops at the ends (D4).
// Within a gesture it steps on from the optimistic target (cleared 1 s after
// the last notch), since the query lags behind the switches.
var scrollStepAt = 0.0, scrollLastAt = 0.0, scrollTarget: (disp: String, n: Int)?   // main thread
func scrollWorkspace(_ name: String, _ env: [String: String]) {
    dropPeek()
    let now = CFAbsoluteTimeGetCurrent(), quiet = now - scrollLastAt >= 1
    scrollLastAt = now
    guard !settling, now - scrollStepAt >= 0.25, let d = Double(env["SCROLL_DELTA"] ?? ""), d != 0,
          let n = Int(name.dropFirst("rift.ws.".count)),
          let disp = lastWs.first(where: { wsNumber($0) == n })?["display_uuid"] as? String else { return }
    let mine = lastWs.filter { $0["display_uuid"] as? String == disp }
    let shown = mine.first { $0["is_focused"] as? Bool == true } ?? mine.first { $0["is_active"] as? Bool == true }
    guard let from = (!quiet && scrollTarget?.disp == disp ? scrollTarget?.n : nil) ?? shown.map(wsNumber) else { return }
    // drawn = has windows, or is the one on screen (applyRift's rule, with the target as "on screen")
    let drawn = mine.filter { ($0["window_count"] as? Int ?? 0) > 0 || wsNumber($0) == from }.map(wsNumber).sorted()
    guard let i = drawn.firstIndex(of: from) else { return }
    let j = i + (d < 0 ? 1 : -1)   // SCROLL_DELTA < 0 -> higher number
    if debug { log("scroll \(name) delta=\(d) from=\(from) drawn=\(drawn) -> \(drawn.indices.contains(j) ? "\(drawn[j])" : "end")") }
    guard drawn.indices.contains(j) else { return }
    scrollStepAt = now
    scrollTarget = (disp, drawn[j])
    switchWorkspace(drawn[j])
}

// Flash an item's border in $ACCENT for 1 s (a colour set, not an animation).
var flashGen: [String: Int] = [:]   // main thread
func flash(_ item: String) {
    let g = (flashGen[item] ?? 0) + 1
    flashGen[item] = g
    sb(["--set", item, "background.border_color=\(c("ACCENT"))", "background.border_width=1"])
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
        if flashGen[item] == g { sb(["--set", item, "background.border_width=0"]) }
    }
}

// 19 · Clicks: left switches; right sends the intended window there and
// follows (Meta+Shift+N); ⌥-right sends it and stays, pointer held
// (Meta+Ctrl+N, like move-stay.sh). Other buttons do nothing.
func clickWorkspace(_ name: String, _ env: [String: String]) {
    guard let n = Int(name.dropFirst("rift.ws.".count)), (1...9).contains(n) else { return }
    if debug { log("click \(name) BUTTON=\(env["BUTTON"] ?? "-") MODIFIER=\(env["MODIFIER"] ?? "-")") }
    scrollTarget = nil
    dropPeek()
    switch env["BUTTON"] {
    case "left":
        switchWorkspace(n)
    case "right":
        guard !settling, let id = sendTarget() else { return }
        if lastWs.first(where: { windows($0).contains { winId($0) == id } }).map(wsNumber) == n { return }
        if debug { log("send log=\(focusLog.map { "\($0.id?.idx ?? 0)" })") }
        sendWindow(id.arg, to: n, stay: optionHeld(env))
    default:
        break
    }
}
func optionHeld(_ env: [String: String]) -> Bool { env["MODIFIER"] == "alt" || NSEvent.modifierFlags.contains(.option) }
// Move window idx to workspace n and follow it, or stay with the pointer held
// (Meta+Ctrl+N, like move-stay.sh); then flash n. Right-click and the
// front-app popup's send rows (`bar_notify send WS= WIN=`) both land here.
func sendWindow(_ idx: String, to n: Int, stay: Bool) {
    if debug { log("send \(idx) -> \(n) \(stay ? "stay" : "follow")") }
    if stay { holdCursor(ms: 400) }
    rift(["execute", "workspace", "move-window", "\(n - 1)", idx] + (stay ? [] : ["--follow"])) { flash("rift.ws.\(n)") }
}

// MARK: - Layout island (24) and front-app actions (23)

func shownWs(_ ws: [[String: Any]]) -> [String: Any]? {   // the focused workspace, else the first visible one
    ws.first { $0["is_focused"] as? Bool == true } ?? ws.first { $0["is_active"] as? Bool == true }
}
func layoutIcon(_ l: String) -> String {
    ["bsp": "󰕰", "traditional": "󰕴", "scrolling": "󰯌"][l] ?? (l.contains("stack") ? "󰯋" : "󰕮")
}
// Scroll on rift_state steps the shown workspace's layout through the popup's
// order (no wrap), one step per 300 ms (events in between are dropped; no
// fork). The new name shows for 1.5 s, over "float" too, and the next notch
// steps on from it, since the query lags behind set-layout.
let layoutOrder = ["bsp", "traditional", "scrolling", "master_stack"]
var layoutStepAt = 0.0, layoutOverride: (mode: String, until: Double)?, layoutGen = 0   // main thread
func scrollLayout(_ env: [String: String]) {
    let now = CFAbsoluteTimeGetCurrent()
    guard !settling, now - layoutStepAt >= 0.3, let d = Double(env["SCROLL_DELTA"] ?? ""), d != 0,
          let f = shownWs(lastWs), let index = f["index"] as? Int else { return }
    let cur = layoutOverride.flatMap { $0.until > now ? $0.mode : nil } ?? f["layout_mode"] as? String ?? ""
    let i = layoutOrder.firstIndex(of: cur) ?? (d < 0 ? -1 : layoutOrder.count)   // stack/floating: enter at an end
    let j = i + (d < 0 ? 1 : -1)   // SCROLL_DELTA < 0 (wheel down) -> next, as on the workspaces
    if debug { log("layout scroll delta=\(d) \(cur) -> \(layoutOrder.indices.contains(j) ? layoutOrder[j] : "end")") }
    guard layoutOrder.indices.contains(j) else { return }
    layoutStepAt = now
    let mode = layoutOrder[j]
    layoutOverride = (mode, now + 1.5)
    layoutGen += 1
    let g = layoutGen
    renderCached()
    flash("rift_state")
    rift(["execute", "workspace", "set-layout", mode, "--workspace-id", "\(index)"])
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        if layoutGen == g { layoutOverride = nil; renderCached() }
    }
}
// Right-click on rift_state: balance (bsp/traditional only; a no-op elsewhere), then flash.
func balanceLayout() {
    guard !settling else { return }
    rift(["execute", "layout", "balance"]) { flash("rift_state") }
}
// `bar_notify app ACTION=hide|quit PID=`: in-process, so no Automation prompt
// (osascript + System Events would raise one). quit = a polite ⌘Q.
func appAction(_ env: [String: String]) {
    guard let pid = pid_t(env["PID"] ?? ""), pid > 1, let app = NSRunningApplication(processIdentifier: pid) else { return }
    if debug { log("app \(env["ACTION"] ?? "-") \(pid) \(app.localizedName ?? "?")") }
    switch env["ACTION"] {
    case "hide": _ = app.hide()
    case "quit": _ = app.terminate()
    default: break
    }
}

// 20 · Hover peek (D6): resting 450 ms on a workspace with windows opens a
// popup listing them, built from lastWs (no rift-cli, no fork; Rift pushes
// every window change, and an open peek re-renders with the next query).
// With a peek open, entering another workspace closes it at once and opens
// that one after 120 ms. Rows exist only while it is open (as fill_popup);
// popup_open names it, so the shared 2 s auto-close and lib.sh treat it like
// any popup. Never over another popup, while displays settle, or on a display
// without the active menu bar (SketchyBar would draw it on the wrong screen).
@_silgen_name("SLSCopyActiveMenuBarDisplayIdentifier")
func SLSCopyActiveMenuBarDisplayIdentifier(_ cid: Int32) -> CFString?
struct PeekRow: Equatable { var icon, label, iconFont, iconColor, labelColor, labelFont: String; var window: String? }
var peekTimer: DispatchWorkItem?, peekPending = ""   // main thread
var peekShown: (n: Int, rows: [PeekRow])?            // the open peek, for in-place refreshes
var peekRows: [String: (n: Int, window: String)] = [:]   // row item -> workspace, window id JSON
let peekRowProps = ["drawing=on", "icon.padding_left=10", "label.padding_right=12", "background.height=24",
                    "scroll_texts=off", "mach_helper=\(BARSD_SERVICE)"]   // lib.sh ROW_PROPS

func peekItem() -> String? { let o = popupOpen(); return o.hasPrefix("rift.ws.") ? o : nil }
func cancelPeek() { peekTimer?.cancel(); peekTimer = nil; peekPending = "" }
func closePeek(_ item: String) {
    sb(["--set", item, "popup.drawing=off"] + removeRows(item))
    if popupOpen() == item { try? FileManager.default.removeItem(atPath: "\(stateDir)/popup_open") }
    peekShown = nil
}
// Clicks and scroll steps on the island close the peek (it would go stale).
func dropPeek() { cancelPeek(); if let o = peekItem() { closePeek(o) } }

func peekEnter(_ name: String) {
    cancelPeek()
    let open = popupOpen(), swap = open.hasPrefix("rift.ws.")
    guard open.isEmpty || swap, open != name, let n = Int(name.dropFirst("rift.ws.".count)) else { return }
    if swap { closePeek(open) }
    guard !settling, lastWs.contains(where: { wsNumber($0) == n && !windows($0).isEmpty }) else { return }
    let work = DispatchWorkItem { openPeek(n) }
    peekTimer = work; peekPending = name
    DispatchQueue.main.asyncAfter(deadline: .now() + (swap ? 0.12 : 0.45), execute: work)
}
func openPeek(_ n: Int) {
    peekTimer = nil; peekPending = ""
    let item = "rift.ws.\(n)", open = popupOpen()
    guard !settling, open.isEmpty || open.hasPrefix("rift.ws."),
          let w = lastWs.first(where: { wsNumber($0) == n }), !windows(w).isEmpty else { return }
    let active = (SLSCopyActiveMenuBarDisplayIdentifier(SLSMainConnectionID()) as String? ?? "").uppercased()
    let disp = (w["display_uuid"] as? String ?? "").uppercased()
    if debug { log("peek \(item) display=\(disp.prefix(8)) active=\(active.prefix(8)) age=\(Int(Date().timeIntervalSince(lastWsAt)))s") }
    guard !active.isEmpty, active == disp else { return }
    if !open.isEmpty && open != item { closePeek(open) }
    if popupTimerItem.hasPrefix("rift.ws.") { cancelPopupTimer() }   // an older peek's close
    writeFile("\(stateDir)/popup_open", "\(item)\n")
    renderPeek(n, w, opening: true)
}
// Re-render an open peek from a fresh query: rows change in place, an emptied workspace closes it.
func refreshPeek() {
    guard let shown = peekShown else { return }
    let item = "rift.ws.\(shown.n)"
    guard popupOpen() == item else { peekShown = nil; return }   // closed by lib.sh or the auto-close
    guard !settling, let w = lastWs.first(where: { wsNumber($0) == shown.n }), !windows(w).isEmpty else {
        closePeek(item); return
    }
    renderPeek(shown.n, w, opening: false)
}

func peekContent(_ n: Int, _ w: [String: Any]) -> [PeekRow] {
    let nerd = "Hack Nerd Font:Bold:14.0", appFont = "sketchybar-app-font:Regular:14.0"
    let label = "Hack Nerd Font:Regular:13.0", muted = "Hack Nerd Font:Regular:12.0"
    let wins = windows(w)
    var rows = [PeekRow(icon: "\u{F05AF}", label: "Workspace \(n) · \(wins.count) window\(wins.count == 1 ? "" : "s")",
                        iconFont: nerd, iconColor: c("ACCENT"), labelColor: c("WHITE"),
                        labelFont: "Hack Nerd Font:Bold:13.0", window: nil)]
    for win in wins.prefix(12) {
        let app = win["app_name"] as? String ?? "?"
        var title = (win["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count > 48 { title = String(title.prefix(48)).trimmingCharacters(in: .whitespaces) + "…" }
        var text = title.isEmpty || title == app ? app : "\(app) — \(title)"
        if win["is_floating"] as? Bool == true { text += " (float)" }
        var col = win["is_focused"] as? Bool == true ? c("GREEN") : c("WHITE")
        if let b = badgeKey(win) { text += Int(b.label) == nil ? " · unread" : " · \(b.label) unread"; col = markColor() }
        let id = winId(win).map { "{\"pid\":\($0.pid),\"idx\":\($0.idx)}" }
        rows.append(PeekRow(icon: icon(for: app), label: text, iconFont: appFont, iconColor: col,
                            labelColor: c("WHITE"), labelFont: label, window: id))
    }
    let m = { (s: String) in PeekRow(icon: "", label: s, iconFont: nerd, iconColor: c("GREY"),
                                     labelColor: c("GREY"), labelFont: muted, window: nil) }
    if wins.count > 12 { rows.append(m("+\(wins.count - 12) more")) }
    rows.append(m("click a window to jump to it"))
    return rows
}
// One sb() call: the rows come from memory, so there is no gather to put a header in front of.
func renderPeek(_ n: Int, _ w: [String: Any], opening: Bool) {
    let item = "rift.ws.\(n)", rows = peekContent(n, w)
    let have = opening ? 0 : peekShown?.rows.count ?? 0
    if !opening, peekShown?.rows == rows { return }
    var cmd: [String] = []
    peekRows = [:]
    for (k, r) in rows.enumerated() {
        let row = "\(item).row.\(k + 1)"
        if k >= have {
            cmd += ["--add", "item", row, "popup.\(item)", "--set", row] + peekRowProps
                 + ["--subscribe", row, "mouse.entered", "mouse.exited", "mouse.clicked"]
        }
        cmd += ["--set", row, "icon=\(r.icon)", "label=\(r.label)", "icon.font=\(r.iconFont)", "icon.color=\(r.iconColor)",
                "label.color=\(r.labelColor)", "label.font=\(r.labelFont)"]
        if let id = r.window { peekRows[row] = (n, id) }
    }
    if have > rows.count { for k in rows.count..<have { cmd += ["--remove", "\(item).row.\(k + 1)"] } }
    if opening { cmd += ["--set", item, "popup.drawing=on"] }
    sb(cmd)
    peekShown = (n, rows)
}
// A window row switches to its workspace and focuses it. No cursor hold here:
// mouse_follows_focus puts the pointer on that window, which is where the
// user is going; held over the closed popup, focus-follows-mouse would focus
// whatever window lies under it instead. Header and footer rows do nothing.
func clickPeekRow(_ name: String) {
    guard let r = peekRows[name], let cut = name.range(of: ".row.") else { return }
    if debug { log("peek click \(name) -> ws \(r.n) window \(r.window)") }
    closePeek(String(name[..<cut.lowerBound]))
    scrollTarget = nil
    rift(["execute", "workspace", "switch", "\(r.n - 1)"])
    rift(["execute", "window", "focus", "--window-id", r.window])
}

// MARK: - Event dispatch

// MARK: - Squeeze: collapse low-priority items where a display is short of room (05-focus/overlap)

// On a narrow display (the 2294 pt built-in) the centre group (date, clock + ring, meeting,
// badges, toast, held) can run into the right group (bella, media, gh, ai, system). barsd
// measures the real layout over Mach (`--query`, ~0.1 ms per item, no fork) after width changes
// it knows of (clock, badges, call/focus, toast, display changes, `bar_notify squeeze`) and on the
// badge tick (3/10/30 s per power profile: bella's label has no event). While a gap between two
// groups on a display is under sqMinGap it collapses the next rung, lowest priority first, and
// lets rungs go again, newest first, once the gap would still be sqMinGap + sqHyst without them:
//   per display (hidden with the `display` mask on the short display only; others unchanged):
//     1 media   2 metrics (cpu, memory, disk)   3 ai   4 gh
//   global (every display, so only while the short display has the active menu bar: a wide
//   display you are working on never changes; leaving the short one lets them all go):
//     5 toast (pill text to 20 chars; the card has it all)   6 badges (pills drop their counts)
//     7 date (icon only)   8 held (icon only)   9 ring (no " · Nm")   10 meeting (shorter titles)
// $STATE_DIR/squeeze lists the applied global rungs (meeting.sh reads it). A new wide item joins
// sqCentre/sqRight (and a rung here if it can collapse); a plugin that widens one sends
// `bar_notify squeeze`.
let sqMinGap = 16.0, sqHyst = 12.0   // px; a rung goes again only if >= 28 px stay
struct SqRung { let name: String; let items: [String]; let width: [String] }   // width: what hiding frees
let sqDisplayRungs = [
    SqRung(name: "media", items: ["media"], width: ["media_island"]),
    SqRung(name: "metrics", items: ["cpu", "memory", "disk"], width: ["cpu", "memory", "disk"]),
    SqRung(name: "ai", items: ["ai"], width: ["ai_island"]),
    SqRung(name: "gh", items: ["gh.reviews", "gh.prs", "gh.stale"], width: ["gh_island"]),
]
let sqGlobalRungs = ["toast", "badges", "date", "held", "ring", "meeting"]
let sqCentre = ["datetime", "meeting_island"] + (1...6).map { "badge.\($0)" } + ["toast", "held"]
let sqRight = ["bella", "media_island", "gh_island", "ai_island", "system"]
let sqLeft = ["workspaces", "rift_state", "front_app"]
let sqPolled: Set = ["disk", "ai", "gh.prs"]   // routine updates stop while hidden everywhere
let squeezeFile = "\(stateDir)/squeeze"

var squeezeRing = false   // main thread (renderClock)
// BARSD_ACTIVE_DISPLAY=<UUID>: tests pretend that display has the active menu bar (no focus moves).
let sqActiveOverride = ProcessInfo.processInfo.environment["BARSD_ACTIVE_DISPLAY"]
var squeezeWork: DispatchWorkItem?, squeezeAt = 0.0   // main thread
// Debounced to the latest deadline asked for, so a check lands after the animations it waits for.
func scheduleSqueeze(after d: Double) {
    let now = Date().timeIntervalSince1970, at = now + d
    if squeezeWork != nil && at <= squeezeAt { return }
    squeezeWork?.cancel(); squeezeAt = at
    let w = DispatchWorkItem {
        squeezeWork = nil
        guard !settling else { return }   // endSettle schedules one
        let ids = displayIds
        let active = (sqActiveOverride ?? SLSCopyActiveMenuBarDisplayIdentifier(SLSMainConnectionID()) as String? ?? "").uppercased()
        sbQueue.async { squeezeCheck(ids, active) }
    }
    squeezeWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: w)
}

// sbQueue only from here on.
var sqLevel: [String: Int] = [:]        // display UUID -> per-display rungs applied
var sqGlobal = 0, sqGlobalFor = ""      // global rungs applied, and for which display (UUID)
var sqSaved = [Double](repeating: 0, count: sqGlobalRungs.count)   // centre px each global rung freed
var sqPending: (rung: Int, id: Int, before: Double)?   // a global rung's saving, measured next time
var sqHoldUntil = 0.0                   // a deferred rung (ring, meeting) is still landing
var sqMasks: [String: String] = [:]     // item -> `display` list last sent ("0" = no display)

struct SqBox { var size = 0.0, pad = 0.0; var on: [Int: (x: Double, w: Double)] = [:] }
func sqBox(_ item: String) -> SqBox? {
    guard let j = sbQuery(["--query", item]) as? [String: Any],
          let br = j["bounding_rects"] as? [String: Any] else { return nil }
    var b = SqBox()
    if j["type"] as? String != "bracket", let g = j["geometry"] as? [String: Any] {   // a bracket's rect has them
        b.pad = (g["padding_left"] as? Double ?? 0) + (g["padding_right"] as? Double ?? 0)
    }
    for (k, v) in br {
        guard k.hasPrefix("display-"), let id = Int(k.dropFirst(8)), let r = v as? [String: Any],
              let o = r["origin"] as? [Double], let s = r["size"] as? [Double], o.count == 2, s.count == 2
        else { continue }
        b.size = max(b.size, s[0])   // kept while masked off a display
        if o[0] > -9000 && s[0] > 1 { b.on[id] = (o[0], s[0]) }   // -9999: not drawn there
    }
    return b
}
struct SqGap { var right = Double.infinity, left = Double.infinity, centre = 0.0 }
func sqMeasure() -> (gaps: [Int: SqGap], free: [Double])? {
    var box: [String: SqBox] = [:]
    for it in Set(sqCentre + sqRight + sqLeft + sqDisplayRungs.flatMap { $0.width }) { box[it] = sqBox(it) }
    guard let dt = box["datetime"] else { return nil }   // SketchyBar busy or reloading
    var gaps: [Int: SqGap] = [:]
    for id in dt.on.keys {
        let c = sqCentre.compactMap { box[$0]?.on[id] }
        guard let cl = c.map({ $0.x }).min(), let cr = c.map({ $0.x + $0.w }).max() else { continue }
        var g = SqGap(); g.centre = cr - cl
        if let rl = sqRight.compactMap({ box[$0]?.on[id]?.x }).min() { g.right = rl - cr }
        if let lr = sqLeft.compactMap({ box[$0]?.on[id] }).map({ $0.x + $0.w }).max() { g.left = cl - lr }
        gaps[id] = g
    }
    let free = sqDisplayRungs.map { r in
        r.width.reduce(0.0) { acc, it in guard let b = box[it], b.size > 1 else { return acc }; return acc + b.size + b.pad }
    }
    return (gaps, free)
}

enum SqStep { case up(String), down(String), globalUp(Int), globalDown, globalReset }
func sqDecide(_ m: (gaps: [Int: SqGap], free: [Double]), _ uuidOf: [Int: String], _ active: String) -> SqStep? {
    if sqGlobal > 0 && sqGlobalFor != active { return .globalReset }
    let byId = m.gaps.sorted { $0.key < $1.key }
    for (id, g) in byId where g.right < sqMinGap || g.left < sqMinGap {
        guard let u = uuidOf[id] else { continue }
        if g.right < sqMinGap && (sqLevel[u] ?? 0) < sqDisplayRungs.count { return .up(u) }
        if u == active && sqGlobal < sqGlobalRungs.count { return .globalUp(id) }
    }
    if sqGlobal > 0, let id = uuidOf.first(where: { $0.value == active })?.key, let g = m.gaps[id] {
        let half = sqSaved[sqGlobal - 1] / 2   // the centre stays centred: each side gets half
        if g.right - half >= sqMinGap + sqHyst && g.left - half >= sqMinGap + sqHyst { return .globalDown }
    }
    for (id, g) in byId {
        guard let u = uuidOf[id], let lv = sqLevel[u], lv > 0, !(sqGlobal > 0 && u == sqGlobalFor) else { continue }
        if g.right - m.free[lv - 1] >= sqMinGap + sqHyst { return .down(u) }
    }
    return nil
}

// Seconds until the rung shows on the bar (0 = sent now, in order before the next query).
func sqSet(_ rung: String, _ on: Bool) -> Double {
    switch rung {   // the "off" values are sketchybarrc's
    case "toast": sbNow(["--set", "toast", "label.max_chars=\(on ? 20 : 64)"])
    case "badges":
        sbNow((1...6).flatMap { ["--set", "badge.\($0)", "label.drawing=\(on ? "off" : "on")", "icon.padding_right=\(on ? 8 : 2)"] })
    case "date": sbNow(["--set", "date", "label.drawing=\(on ? "off" : "on")"])
    case "held": sbNow(["--set", "held", "label.drawing=\(on ? "off" : "on")", "icon.padding_right=\(on ? 10 : 4)"])
    case "ring": DispatchQueue.main.async { squeezeRing = on; renderClock() }; return 0.4
    case "meeting":   // meeting.sh reads $STATE_DIR/squeeze (written first); anim: wait for it
        DispatchQueue.main.async { spawnScript("meeting", ["NAME": "meeting", "SENDER": "forced"]) }; return 1.8
    default: break
    }
    return 0
}
func sqWriteState() {
    let on = sqGlobalRungs.prefix(sqGlobal)
    if on.isEmpty { try? FileManager.default.removeItem(atPath: squeezeFile) }
    else { writeFile(squeezeFile, on.joined(separator: " ") + "\n") }
}
// Per-display rungs: show each rung's items on every display that has not reached it.
func sqMask(_ ids: [String: Int]) {
    guard !ids.isEmpty else { return }
    for (r, rung) in sqDisplayRungs.enumerated() {
        let show = ids.filter { (sqLevel[$0.key] ?? 0) <= r }.map { $0.value }.sorted()
        let v = show.isEmpty ? "0" : show.map(String.init).joined(separator: ",")
        for it in rung.items where sqMasks[it] != v && !(sqMasks[it] == nil && show.count == ids.count) {
            sbNow(["--set", it, "display=\(v)"])
            if sqMasks[it] == "0" && sqPolled.contains(it) {   // back from hidden everywhere: refresh now
                DispatchQueue.main.async { spawnScript(it, ["NAME": it, "SENDER": "routine"]) }
            }
            sqMasks[it] = v
        }
    }
}
func sqApply(_ s: SqStep, _ m: (gaps: [Int: SqGap], free: [Double]), _ ids: [String: Int], _ active: String) -> Double {
    switch s {
    case .up(let u): sqLevel[u, default: 0] += 1; sqMask(ids); return 0
    case .down(let u): sqLevel[u, default: 1] -= 1; if sqLevel[u] == 0 { sqLevel[u] = nil }; sqMask(ids); return 0
    case .globalUp(let id):
        if sqGlobal == 0 { sqGlobalFor = active }
        sqPending = (sqGlobal, id, m.gaps[id]?.centre ?? 0)
        sqGlobal += 1; sqWriteState()
        return sqSet(sqGlobalRungs[sqGlobal - 1], true)
    case .globalDown:
        sqGlobal -= 1; sqWriteState()
        return sqSet(sqGlobalRungs[sqGlobal], false)
    case .globalReset:
        let was = sqGlobal
        sqGlobal = 0; sqWriteState()
        return (0..<was).reversed().map { sqSet(sqGlobalRungs[$0], false) }.max() ?? 0
    }
}
func squeezeCheck(_ ids: [String: Int], _ active: String) {
    guard Date().timeIntervalSince1970 >= sqHoldUntil else { return }   // its own re-check follows
    var uuidOf: [Int: String] = [:]
    for (u, i) in ids { uuidOf[i] = u }
    sqLevel = sqLevel.filter { ids[$0.key] != nil }   // unplugged
    for _ in 0..<24 {
        guard let m = sqMeasure() else { break }
        if let p = sqPending, let g = m.gaps[p.id] { sqSaved[p.rung] = max(0, p.before - g.centre); sqPending = nil }
        guard let step = sqDecide(m, uuidOf, active) else { break }
        if debug { log("squeeze \(step) gaps \(m.gaps.mapValues { "\(Int($0.left))/\(Int($0.right))" })") }
        let wait = sqApply(step, m, ids, active)
        if wait > 0 {
            sqHoldUntil = Date().timeIntervalSince1970 + wait
            DispatchQueue.main.async { scheduleSqueeze(after: wait + 0.05) }
            break
        }
    }
    sqMask(ids)   // follows display-set changes
}
// barsd start: undo what an earlier barsd left (after a reload the items are fresh anyway).
func squeezeStart() {
    let was = (readFile(squeezeFile) ?? "").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
    try? FileManager.default.removeItem(atPath: squeezeFile)
    let ids = displayIds
    sbQueue.async {
        for r in was where r != "ring" { _ = sqSet(r, false) }
        let all = ids.values.sorted().map(String.init).joined(separator: ",")
        for it in sqDisplayRungs.flatMap({ $0.items }) {
            let g = (sbQuery(["--query", it]) as? [String: Any])?["geometry"] as? [String: Any]
            if let mask = g?["associated_display_mask"] as? Int, mask != 0, !all.isEmpty { sbNow(["--set", it, "display=\(all)"]) }
        }
    }
    scheduleSqueeze(after: 1)
}

func isPart(_ item: String, of owner: String) -> Bool {
    !owner.isEmpty && (item == owner || item.hasPrefix(owner + "."))
}

func dispatch(_ env: [String: String]) {
    let name = env["NAME"] ?? "", sender = env["SENDER"] ?? ""
    if debug { log("\(name) \(sender) open=\(popupOpen())") }
    if name == "barsd" {   // internal commands from bar_notify
        switch sender {
        case "rift": scheduleRift()
        case "arm":   // toast.sh arms its pill each time it shows one: re-check the room then
            armPopup(env["ITEM"] ?? "", after: Double(env["DELAY"] ?? "") ?? popupClose)
            if env["ITEM"] == "toast" { scheduleSqueeze(after: 0.6) }
        case "cancel": cancelPopupTimer()
        case "badges", "snooze": updateBadges(force: true)   // snooze: badges.sh rewrote snooze.tsv
        case "keepawake": keepAwakeTick()
        case "media": startMediaTicker(seek: Double(env["SEEK"] ?? ""))
        case "mic": audioQueue.async { micSync(deviceChange: false) }
        case "call": callMode = env["ON"] == "1"; updateBadges(force: true)
        case "focus": focusChanged()   // focus.sh start / extend / stop
        case "macos_focus": macFocusPushed(env["STATE"] ?? "", since: Double(env["SINCE"] ?? ""))   // sketchybar-events
        case "power": cachedProfile = nil; scheduleBadges(); scheduleRift(); scheduleSqueeze(after: 0.6)
        case "reload": cachedProfile = nil; loadRoutes(); loadColors(); loadAwayMin(); attachItems(); scheduleRift(); focusChanged(); macFocusCheck()
            scheduleSqueeze(after: 0.6)
        case "squeeze": scheduleSqueeze(after: 0.6)   // a plugin widened an item (held pill, …)
        case "app": appAction(env)   // front_app.sh: Hide / Quit rows
        case "send":   // front_app.sh: send rows (MODIFIER=alt = stay)
            if !settling, let n = Int(env["WS"] ?? ""), (1...9).contains(n), let w = env["WIN"], Int(w) != nil {
                sendWindow(w, to: n, stay: optionHeld(env))
            }
        default: break
        }
        return
    }
    switch sender {
    // The open popup's owner and its rows count as "inside": entering one
    // pauses the auto-close timer, leaving one restarts it (the bar's
    // exited.global has already fired once the mouse is in the popup).
    case "mouse.entered":
        let open = popupOpen()
        if isPart(name, of: open) || isPart(name, of: "toast") { cancelPopupTimer() }
        hover(name, true)
        if name.hasPrefix("rift.ws.") && !name.contains(".row.") { peekEnter(name) }
        if scriptHover.contains(name) { spawnScript(name, env) }
    case "mouse.exited":
        hover(name, false)
        if name == peekPending { cancelPeek() }
        if scriptHover.contains(name) { spawnScript(name, env) }
        let open = popupOpen()
        if isPart(name, of: "toast") { armPopup("toast", after: popupClose) }
        else if isPart(name, of: open) { armPopup(open, after: popupClose) }
    case "mouse.exited.global":
        if popupOpen() == name { armPopup(name, after: popupClose) }
    case "mouse.clicked" where name.hasPrefix("rift.ws.") && !name.contains(".row."):
        clickWorkspace(name, env)
    case "mouse.clicked" where name.hasPrefix("rift.ws."):   // a peek row
        clickPeekRow(name)
    case "mouse.clicked" where name == "rift_state" && env["BUTTON"] == "right":
        balanceLayout()
    case "mouse.clicked":
        cancelPopupTimer(); spawnScript(name, env)
    case "mouse.scrolled" where name.hasPrefix("rift.ws.") && !name.contains(".row."):
        scrollWorkspace(name, env)
    case "mouse.scrolled" where name == "rift_state":
        scrollLayout(env)
    case "mouse.scrolled" where name == "volume" || name == "media":
        scrollVolume(env)
    case "volume_change" where name == "volume":
        volumeChanged()
    case "av_update" where name == "av.mic":   // av.sh still runs (av.cam, call mode)
        micInUse = env["MIC"] == "on"; renderMic(); spawnScript(name, env)
    case "front_app_switched" where name == "front_app":
        frontApp(env["INFO"] ?? "")
    case "display_change" where name == "barsd.events":
        // SketchyBar also sends this whenever the active display changes (focus
        // or the pointer crossing monitors); only a changed display set or
        // arrangement needs the settle loop (which also mutes the gestures).
        let before = displayIds
        refreshDisplays()
        if displayIds != before || settling { beginSettle() }
        scheduleRift(); scheduleSqueeze(after: 0.3)   // also every active-display change
    case "system_will_sleep" where name == "barsd.events":
        awayBegin()
    case "system_woke" where name == "barsd.events":
        focusChanged(redraw: false); macFocusCheck()   // before awayEnd: an off while asleep folds in
        updateClock(); updateBadges(force: true); scheduleRift()
        if !screenLocked() { awayEnd() }   // still locked: the unlock ends the away period
    case "forced" where name == "barsd.events":
        updateClock(); updateBadges(force: true); scheduleRift()
    default:
        if name != "barsd.events" { spawnScript(name, env) }
    }
}

let handler: bm_handler = { data, len in
    guard let data = data else { return }
    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: Int(len))
    var parts: [String] = [], cur: [UInt8] = []
    for b in bytes {
        if b == 0 { parts.append(String(decoding: cur, as: UTF8.self)); cur.removeAll(keepingCapacity: true) }
        else { cur.append(b) }
    }
    var env: [String: String] = [:]
    var i = 0
    while i + 1 < parts.count { if !parts[i].isEmpty { env[parts[i]] = parts[i + 1] }; i += 2 }
    dispatch(env)
}

// Point every routed item's events at us (also re-attaches after a restart).
func attachItems() {
    var cmd: [String] = []
    for item in routes.keys.sorted() { cmd += ["--set", item, "mach_helper=\(BARSD_SERVICE)"] }
    sb(cmd)
}

// MARK: - main

guard barsd_server_begin(handler) else {
    FileHandle.standardError.write("barsd: could not register \(BARSD_SERVICE) (already running?)\n".data(using: .utf8)!)
    exit(1)
}
try? FileManager.default.createDirectory(atPath: stateDir, withIntermediateDirectories: true)
loadColors(); loadIcons(); loadRoutes()
attachItems()
refreshDisplays()
for line in (readFile("\(stateDir)/seen.tsv") ?? "").split(separator: "\n") {
    let f = line.split(separator: "\t"); if f.count == 2, let t = Int(f[1]) { seen[String(f[0])] = t }
}
if let app = NSWorkspace.shared.frontmostApplication?.localizedName { frontApp(app) }
startAwayWatch()   // before focusChanged: a block due while locked folds into the away card
loadMacFocusPush()   // before focusChanged: a manual block due now checks the macOS Focus
focusChanged(redraw: false); updateClock(); scheduleClock()
startMacFocusWatch()   // after startAwayWatch, like focusChanged
updateBadges(force: true); scheduleBadges()
squeezeStart()
startAudioWatch()
riftPending = true; renderRift()
writeFile("\(stateDir)/barsd.ready", "\(getpid())\n")
RunLoop.main.run()
