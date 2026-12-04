// Cowbell helper: menu bar icon, global hotkeys, push-to-talk dictation and call detection.
//
// Hotkeys (Carbon RegisterEventHotKey, no permission needed):
//   Control+Option+S skip · X stop and clear · R read full reply · L replay · J jump to session
//   Control+Option+C catch me up · F focus mode · M mute project · = / - faster / slower
// Push-to-talk, like Wispr Flow:
//   hold Control+Option alone        -> speak -> release: text is typed where you are
//   hold Control+Option+Shift        -> speak -> release: sent to the session that last spoke
//   pressing any other key while holding cancels (so the hotkeys above still work)
//   A pill at the bottom of the screen shows the sound level, then processing, then done.
// Call detection: asks Core Audio every second whether any app records from a microphone.
import AppKit
import AVFoundation
import Carbon
import CoreAudio
import ApplicationServices
import SwiftUI

let home = NSString(string: "~").expandingTildeInPath
let ctl = home + "/.local/share/cowbell/cowbell"
let stateDir = home + "/.local/state/cowbell"
let sockPath = stateDir + "/voice.sock"
let statusPath = stateDir + "/status.json"
let historyPath = stateDir + "/history.json"
let dictationsPath = stateDir + "/dictations.json"
let logPath = stateDir + "/daemon.log"
let configPath = home + "/.local/share/cowbell/config.json"
let dictationWav = stateDir + "/dictation.wav"

func log(_ s: String) { print(s); fflush(stdout) }

// install.sh renders the app icon with: cowbell-helper --render-icon out.png
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--render-icon" {
    exit(renderAppIcon(to: CommandLine.arguments[2]) ? 0 : 1)
}

/// Messages to the service go out one at a time, in order, over its socket. (Launching a process per
/// message let a quick "listen_cancel" overtake its "listen_start", leaving the service stuck listening.)
let serviceQueue = DispatchQueue(label: "cowbell.service")

func send(_ args: [String]) {
    guard let type = args.first else { return }
    var obj: [String: Any] = ["type": type]
    if args.count > 1 {
        if type == "unmute" { obj["project"] = args[1] } else if let id = Int(args[1]) { obj["id"] = id }
    }
    post(obj)
}

/// Send JSON to the voice service and wait for its JSON answer (used for dictation).
func askService(_ obj: [String: Any], timeout: Int = 60) -> [String: Any]? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var tv = timeval(tv_sec: timeout, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(sockPath.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.prefix(p.count - 1).enumerated() { p[i] = b } }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard ok == 0, let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
    shutdown(fd, SHUT_WR)
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        out.append(buf, count: n)
    }
    return try? JSONSerialization.jsonObject(with: out) as? [String: Any]
}

// ---------------------------------------------------------------- hotkeys
let actions: [UInt32: String] = [1: "skip", 2: "stop", 3: "more", 4: "replay", 5: "faster", 6: "slower",
                                 7: "jump", 8: "focus", 9: "catchup", 10: "mute"]
var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
    var hk = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    if let a = actions[hk.id] { send([a]) }
    return noErr
}, 1, &spec, nil, nil)

let keys: [(Int, UInt32, String)] = [
    (kVK_ANSI_S, 1, "S"), (kVK_ANSI_X, 2, "X"), (kVK_ANSI_R, 3, "R"), (kVK_ANSI_L, 4, "L"),
    (kVK_ANSI_Equal, 5, "="), (kVK_ANSI_Minus, 6, "-"), (kVK_ANSI_J, 7, "J"), (kVK_ANSI_F, 8, "F"),
    (kVK_ANSI_C, 9, "C"), (kVK_ANSI_M, 10, "M"),
]
/// Is this part installed (install.sh writes ~/.local/share/cowbell/installed) and not turned off in config.json?
func partOn(_ part: String) -> Bool {
    let base = home + "/.local/share/cowbell/"
    if let s = try? String(contentsOfFile: base + "installed", encoding: .utf8),
       !s.split(whereSeparator: { $0 == " " || $0 == "\n" }).contains(Substring(part)) { return false }
    if let d = FileManager.default.contents(atPath: base + "config.json"),
       let c = try? JSONSerialization.jsonObject(with: d) as? [String: Any], c[part] as? Bool == false { return false }
    return true
}

// Voice keys only when the voice is on: a dictation-only install leaves Control+Option letters to other apps.
var refs = [EventHotKeyRef?](repeating: nil, count: keys.count)
if !partOn("voice") { log("voice is off: Control+Option voice keys not registered") }
for (i, (key, id, name)) in keys.enumerated() where partOn("voice") {
    let status = RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x43564F58), id: id),
                                     GetApplicationEventTarget(), 0, &refs[i])
    log(status == noErr ? "registered Control+Option+\(name)" : "FAILED to register Control+Option+\(name) (status \(status))")
}

// ---------------------------------------------------------------- call detection
func micInUse() -> Bool {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                          mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return false }
    var procs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &procs) == noErr else { return false }
    let myPid = getpid()
    for p in procs {
        var pidAddr = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var ps = UInt32(MemoryLayout<pid_t>.size)
        if AudioObjectGetPropertyData(p, &pidAddr, 0, nil, &ps, &pid) == noErr && pid == myPid { continue }  // our own dictation
        var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                           mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var s = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(p, &a, 0, nil, &s, &running) == noErr && running != 0 { return true }
    }
    return false
}

// ---------------------------------------------------------------- the pill
// SwiftUI inside one fixed-size transparent panel: the panel never resizes or moves while shown,
// only the capsule inside changes size (spring). Bars are drawn once per display frame
// (TimelineView .animation), from a smoothed level envelope: fast attack, slow release.
enum PillMode: Equatable { case listening, processing, done(String), failed(String) }

final class PillModel: ObservableObject {
    @Published var mode: PillMode = .listening
    @Published var visible = false
    @Published var micLive = false
    var target: CGFloat = 0      // newest mic level, 0...1
    var env: CGFloat = 0         // smoothed level drawn on screen
    var lastT: Double = 0

    /// Advance the envelope to time t. Attack 25 ms, release 140 ms, frame-rate independent.
    func step(_ t: Double) -> CGFloat {
        let dt = lastT == 0 ? 1.0 / 120 : min(0.1, max(0, t - lastT))
        lastT = t
        let tau = target > env ? 0.025 : 0.14
        env += (target - env) * CGFloat(1 - exp(-dt / tau))
        return env
    }
}

/// Ten mirrored bars, taller in the centre, each with a slow ripple so silence still looks alive.
struct PillBars: View {
    @ObservedObject var m: PillModel
    var thinking: Bool
    static let n = 10, w: CGFloat = 2.5, gap: CGFloat = 2.5, maxH: CGFloat = 18

    static func ripple(_ t: Double) -> Double {   // 1 → 1.2 → 1.5 → 1.1 → 1.3 → 1 over one second
        let keys: [(Double, Double)] = [(0, 1), (0.2, 1.2), (0.4, 1.5), (0.8, 1.1), (0.9, 1.3), (1.0, 1)]
        let x = t - floor(t)
        for i in 1..<keys.count where x <= keys[i].0 {
            let (t0, v0) = keys[i - 1], (t1, v1) = keys[i]
            let u = (x - t0) / (t1 - t0), s = u * u * (3 - 2 * u)   // smoothstep
            return v0 + (v1 - v0) * s
        }
        return 1
    }

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                let level = thinking ? 0 : m.step(t)
                let total = CGFloat(Self.n) * Self.w + CGFloat(Self.n - 1) * Self.gap
                var x = (size.width - total) / 2
                for i in 0..<Self.n {
                    let d = abs(Double(i) - 4.5)
                    let centre = 1 - (Double(i) - 4.5) * (Double(i) - 4.5) / 30
                    let h: CGFloat
                    let alpha: Double
                    if thinking {   // a soft wave travelling left to right
                        let wave = 0.5 + 0.5 * sin(t * 6 - Double(i) * 0.7)
                        h = 2 + 5 * CGFloat(wave * centre)
                        alpha = 0.35 + 0.45 * wave
                    } else {
                        let r = Self.ripple(t * 0.9 - d * 0.1)
                        h = max(2, min(Self.maxH, 2 + (Self.maxH - 2) * level * CGFloat(centre * r / 1.5)))
                        alpha = m.micLive ? 1 : 0.4
                    }
                    let rect = CGRect(x: x, y: (size.height - h) / 2, width: Self.w, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: Self.w / 2), with: .color(.white.opacity(alpha)))
                    x += Self.w + Self.gap
                }
            }
        }
        .frame(width: CGFloat(Self.n) * (Self.w + Self.gap) - Self.gap, height: Self.maxH)
    }
}

/// Eight dots in a ring, each fading in turn.
struct PillSpinner: View {
    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                let c = CGPoint(x: size.width / 2, y: size.height / 2), r = size.width / 2 - 1.5
                for i in 0..<8 {
                    let a = Double(i) / 8 * 2 * .pi - .pi / 2
                    let head = (t * 1.25).truncatingRemainder(dividingBy: 1) * 8
                    let age = (head - Double(i) + 8).truncatingRemainder(dividingBy: 8)
                    let o = 0.2 + 0.8 * max(0, 1 - age / 6)
                    let p = CGPoint(x: c.x + r * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a)))
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 1.2, y: p.y - 1.2, width: 2.4, height: 2.4)), with: .color(.white.opacity(o)))
                }
            }
        }
        .frame(width: 13, height: 13)
    }
}

struct PillContent: View {
    @ObservedObject var m: PillModel
    var failed: Bool { if case .failed = m.mode { return true }; return false }

    var body: some View {
        content
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(Color.black))
            .overlay(Capsule().strokeBorder(failed ? Color(red: 0.93, green: 0.42, blue: 0.42) : Color(white: 0.19), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .scaleEffect(m.visible ? 1 : 0.88, anchor: .bottom)
            .opacity(m.visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 14)
            .animation(m.visible ? .spring(duration: 0.32, bounce: 0.18) : .easeIn(duration: 0.18), value: m.visible)
            .animation(.spring(duration: 0.34, bounce: 0.12), value: m.mode)
    }

    @ViewBuilder var content: some View {
        switch m.mode {
        case .listening:
            PillBars(m: m, thinking: false)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
        case .processing:
            HStack(spacing: 9) {
                PillBars(m: m, thinking: true)
                PillSpinner()
            }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        case .done(let label), .failed(let label):
            let ok: Bool = { if case .done = m.mode { return true }; return false }()
            HStack(spacing: 6) {
                Image(systemName: ok ? "checkmark" : "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ok ? Color(red: 0.2, green: 0.84, blue: 0.48) : Color(red: 0.93, green: 0.42, blue: 0.42))
                if !label.isEmpty {
                    Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.7)))
        }
    }
}

final class Pill {
    private(set) var panel: NSPanel
    let model = PillModel()
    var hideWork: DispatchWorkItem?
    static let size = NSSize(width: 460, height: 76)   // fixed; the capsule inside sizes itself

    init() {
        panel = Pill.makePanel(model)
    }

    /// A FRESH window for every appearance, never one reused from launch.
    ///
    /// Observed 2026-12-04: after the helper had run for ~22 hours, the pill
    /// stopped appearing over full-screen apps. The window server kept the
    /// window but reported it off-screen on every hold, while a newly made
    /// window with the identical level and collection behaviour showed over the
    /// same full-screen kitty. Restarting the helper fixed it. What wedged the
    /// old window was not caught (display sleep or a monitor reconnect are the
    /// suspects), so rather than guess at it, the pill never lives long enough
    /// to be wedged: a 460×76 borderless panel costs nothing to rebuild.
    /// `checkOnScreen` logs if this ever stops being enough.
    static func makePanel(_ model: PillModel) -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Pill.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isReleasedWhenClosed = false   // ARC owns it; close() must not free it a second time
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false              // the capsule draws its own shadow, so it never goes stale
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: PillContent(m: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: Pill.size)
        p.contentView = host
        return p
    }

    /// Ask the window server, not AppKit: the wedged window was ordered front
    /// on every hold and still never reached the screen.
    func checkOnScreen(_ p: NSPanel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard p === self.panel, self.model.visible else { return }   // replaced or hidden since
            let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(p.windowNumber))
                as? [[String: Any]]
            let on = info?.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
            log(on ? "pill: on screen (front app: \(front))"
                   : "pill: NOT on screen (front app: \(front), active space: \(p.isOnActiveSpace))")
        }
    }

    func show(_ s: PillMode) {
        hideWork?.cancel()
        if !panel.isVisible || !model.visible {
            panel.orderOut(nil)
            panel.close()
            panel = Pill.makePanel(model)
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main!
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - Pill.size.width / 2, y: f.minY + 6))
            var tx = Transaction(); tx.disablesAnimations = true
            withTransaction(tx) { model.mode = s }
            model.env = 0; model.target = 0; model.lastT = 0
            panel.orderFrontRegardless()
            DispatchQueue.main.async { self.model.visible = true }
            checkOnScreen(panel)
        } else {
            model.mode = s
        }
        if case .listening = s { model.micLive = false }
        if case .done = s { hide(after: 1.1) }
        if case .failed = s { hide(after: 2.2) }
    }

    func level(_ rms: CGFloat) {
        // dBFS → 0...1: -55 dB is silence, -10 dB is loud speech
        let db = 20 * log10(max(rms, 1e-6))
        model.target = min(1, max(0, (db + 55) / 45))
        if !model.micLive { model.micLive = true }
    }

    func hide(after: Double = 0) {
        hideWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.visible = false
            let gone = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
            self.hideWork = gone
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: gone)
        }
        hideWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
    }
}

// ---------------------------------------------------------------- recording
final class Recorder {
    var engine = AVAudioEngine()
    var samples = [Float]()
    let lock = NSLock()
    var converter: AVAudioConverter?
    let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    var onLevel: ((CGFloat) -> Void)?
    var running = false

    func start() -> Bool {
        lock.lock(); samples.removeAll(keepingCapacity: true); lock.unlock()
        engine = AVAudioEngine()      // fresh each time: a reused engine can go silent after the mic device changes
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0 else { log("no microphone input"); return false }
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buf, _ in
            guard let self, let conv = self.converter else { return }
            if let ch = buf.floatChannelData?[0] {
                var sum: Float = 0
                for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
                let rms = sqrt(sum / Float(max(1, buf.frameLength)))
                DispatchQueue.main.async { self.onLevel?(CGFloat(rms)) }
            }
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / inFormat.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: self.outFormat, frameCapacity: cap) else { return }
            var fed = false
            var err: NSError?
            conv.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            if let d = out.floatChannelData?[0] {
                self.lock.lock(); self.samples.append(contentsOf: UnsafeBufferPointer(start: d, count: Int(out.frameLength))); self.lock.unlock()
            }
        }
        do { try engine.start(); running = true; return true } catch { log("audio engine failed: \(error)"); input.removeTap(onBus: 0); return false }
    }

    /// Stop and return seconds recorded.
    func stop() -> Double {
        guard running else { return 0 }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
        lock.lock(); defer { lock.unlock() }
        return Double(samples.count) / 16000
    }

    func writeWav(_ path: String) -> Bool {
        lock.lock(); let s = samples; lock.unlock()
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + s.count * 2)); d.append("WAVEfmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(s.count * 2))
        var pcm = [Int16](repeating: 0, count: s.count)
        for i in 0..<s.count { pcm[i] = Int16(max(-1, min(1, s[i])) * 32767) }
        pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return FileManager.default.createFile(atPath: path, contents: d)
    }
}

// ---------------------------------------------------------------- push-to-talk
final class PushToTalk {
    enum Phase { case idle, armed(Date), recording(Date), blocked }
    var phase: Phase = .idle
    var replyMode = false
    let rec = Recorder()
    let pill = Pill()
    var selfRecordingUntil = Date.distantPast   // ignore our own mic use in call detection
    let modifierKeys: Set<Int> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    init() {
        rec.onLevel = { [weak self] l in self?.pill.level(l) }
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
    }

    func otherKeyDown() -> Bool {
        for k in 0..<0x7F where !modifierKeys.contains(k) {
            if CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(k)) { return true }
        }
        return false
    }

    var isEnabled: () -> Bool = { true }     // false when installed with --only voice

    func tick() {
        if case .idle = phase, !isEnabled() { return }
        let f = CGEventSource.flagsState(.combinedSessionState)
        let ctrlOpt = f.contains(.maskControl) && f.contains(.maskAlternate)
        let cmd = f.contains(.maskCommand)
        switch phase {
        case .idle:
            if ctrlOpt && !cmd && !otherKeyDown() { phase = .armed(Date()); replyMode = f.contains(.maskShift) }
        case .armed(let t):
            if !ctrlOpt { phase = .idle }
            else if cmd || otherKeyDown() { phase = .blocked }
            else if Date().timeIntervalSince(t) > 0.18 { begin() }
        case .recording(let t):
            if f.contains(.maskShift) { replyMode = true }
            if cmd || otherKeyDown() { cancel(); phase = .blocked }
            else if !ctrlOpt { finish(duration: Date().timeIntervalSince(t)) }
            selfRecordingUntil = Date().addingTimeInterval(1.5)
        case .blocked:
            if !f.contains(.maskControl) && !f.contains(.maskAlternate) { phase = .idle }
        }
    }

    func begin() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            AVCaptureDevice.requestAccess(for: .audio) { ok in log("microphone access: \(ok)") }
            pill.show(.failed("Allow the microphone, then try again"))
            phase = .blocked
            return
        }
        send(["listen_start"])
        selfRecordingUntil = Date().addingTimeInterval(1.5)
        guard rec.start() else {
            log("ptt: microphone failed to start"); send(["listen_cancel"])
            pill.show(.failed("Microphone unavailable")); phase = .blocked; return
        }
        log("ptt: recording" + (replyMode ? " (reply mode)" : ""))
        phase = .recording(Date())
        pill.show(.listening)
    }

    func cancel() {
        log("ptt: cancelled (another key pressed)")
        _ = rec.stop()
        pill.hide()
        send(["listen_cancel"])
    }

    func finish(duration: Double) {
        let secs = rec.stop()
        phase = .idle
        log(String(format: "ptt: released after %.2f s, %.2f s of audio", duration, secs))
        guard duration > 0.45 else { pill.hide(); send(["listen_cancel"]); return }
        guard secs > 0.3 else {
            log("ptt: no audio came from the microphone")
            pill.show(.failed("No sound from the microphone")); send(["listen_cancel"]); return
        }
        guard rec.writeWav(dictationWav) else { pill.show(.failed("Could not save audio")); send(["listen_cancel"]); return }
        pill.show(.processing)
        let mode = replyMode ? "reply" : "insert"
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        DispatchQueue.global().async {
            serviceQueue.sync {}      // let listen_start and anything before it go out first
            let r = askService(["type": "dictate", "path": dictationWav, "mode": mode, "front_app": front,
                                "can_paste": AXIsProcessTrusted()])
            DispatchQueue.main.async { self.deliver(r) }
        }
    }

    func deliver(_ r: [String: Any]?) {
        guard let r, r["ok"] as? Bool == true, let text = r["text"] as? String else {
            log("ptt: failed: \((r?["error"] as? String) ?? "no answer from the voice service")")
            pill.show(.failed((r?["error"] as? String) ?? "Voice service not answering"))
            return
        }
        log("ptt: delivered (\(r["action"] as? String ?? "paste"), \(text.count) characters)")
        switch r["action"] as? String ?? "paste" {
        case "reply": pill.show(.done("Sent to \(r["target"] as? String ?? "session")"))
        case "pane": pill.show(.done(""))
        default: paste(text)
        }
    }

    func paste(_ text: String) {
        let pb = NSPasteboard.general
        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        guard trusted else {
            pb.clearContents(); pb.setString(text, forType: .string)
            pill.show(.done("Copied: press ⌘V"))
            return
        }
        let saved = pb.string(forType: .string)
        pb.clearContents(); pb.setString(text, forType: .string)
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        pill.show(.done(""))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if let saved { pb.clearContents(); pb.setString(saved, forType: .string) }
        }
    }
}

// ---------------------------------------------------------------- reading window
final class Reader {
    var window: NSWindow?
    func open(title: String, spoken: String, full: String) {
        let w = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = title
        let scroll = NSScrollView(frame: w.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        let tv = NSTextView(frame: scroll.bounds)
        tv.isEditable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = NSSize(width: 14, height: 14)
        let s = NSMutableAttributedString()
        if spoken != full {
            s.append(NSAttributedString(string: "What it said\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
            s.append(NSAttributedString(string: spoken + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]))
            s.append(NSAttributedString(string: "Full reply\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        s.append(NSAttributedString(string: full, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        tv.textStorage?.setAttributedString(s)
        scroll.documentView = tv
        w.contentView = scroll
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

// ---------------------------------------------------------------- logo
// The Cowbell mark: a pill (the same shape as the dictation pill) with four voice bars inside.
// 18x18 pt template image, drawn in code so each state can animate it: the bars move while it
// speaks, follow your voice while you dictate, pulse while it works, become dots in focus mode
// and a pause sign on a call.
enum IconState: Equatable { case idle, speaking, listening, processing, focus, call }

/// Draw the mark into `rect` (geometry is in an 18x18 grid, y pointing down).
/// `bars` colours the bars (nil = same as the outline).
func drawLogo(_ s: IconState, t: Double, level: CGFloat, in rect: NSRect, color: NSColor,
              stroke: CGFloat = 1.5, bars: NSGradient? = nil) {
    let k = rect.width / 18
    guard let g = NSGraphicsContext.current?.cgContext else { return }
    g.saveGState()
    g.translateBy(x: rect.minX, y: rect.maxY)
    g.scaleBy(x: k, y: -k)
    color.set()
    let pill = NSBezierPath(roundedRect: NSRect(x: 1.25, y: 4.75, width: 15.5, height: 8.5), xRadius: 4.25, yRadius: 4.25)
    pill.lineWidth = stroke; pill.stroke()

    let xs: [CGFloat] = [5.4, 7.8, 10.2, 12.6], base: [CGFloat] = [2.4, 4.8, 3.8, 2.2], w: CGFloat = 1.4, cy: CGFloat = 9
    func bar(_ i: Int, _ h: CGFloat, alpha: CGFloat = 1) {
        let h = max(w, min(5.4, h))
        let p = NSBezierPath(roundedRect: NSRect(x: xs[i] - w / 2, y: cy - h / 2, width: w, height: h), xRadius: w / 2, yRadius: w / 2)
        if let bars { bars.draw(in: p, angle: 90) } else { color.withAlphaComponent(color.alphaComponent * alpha).set(); p.fill() }
    }
    switch s {
    case .idle:
        for i in 0..<4 { bar(i, base[i]) }
    case .speaking:
        for i in 0..<4 {
            let v = abs(sin(t * [7.1, 9.3, 8.2, 6.4][i] + Double(i) * 1.7))
            bar(i, base[i] * CGFloat(0.5 + 0.65 * v))
        }
    case .listening:
        for i in 0..<4 { bar(i, 1.4 + (base[i] + 1.2) * level * [0.8, 1, 0.95, 0.8][i]) }
    case .processing:
        for i in 0..<4 {
            let on = Int(t / 0.13) % 4 == i
            bar(i, on ? base[i] + 0.6 : base[i] * 0.5, alpha: on ? 1 : 0.45)
        }
    case .focus:
        for i in 0..<4 { bar(i, w) }
    case .call:
        bar(1, 4, alpha: 0.5); bar(2, 4, alpha: 0.5)
    }
    g.restoreGState()
}

func logoImage(_ s: IconState, t: Double = 0, level: CGFloat = 0) -> NSImage {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
        drawLogo(s, t: t, level: level, in: r, color: .black); return true
    }
    img.isTemplate = true
    img.accessibilityDescription = "Cowbell"
    return img
}

/// The 1024 px app icon: a flat light grey squircle (#D8D8D8) with the pill mark in charcoal (#3F4345).
func renderAppIcon(to path: String) -> Bool {
    let n = 1024
    guard let raw = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let rep = raw.retagging(with: .sRGB),          // sRGB, so the hex colours land exactly
          let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return false }
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = ctx
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)       // Apple's macOS icon grid
    let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
    NSGraphicsContext.current?.saveGraphicsState()
    let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = 24; sh.shadowOffset = NSSize(width: 0, height: -10)
    sh.set()
    let light = NSColor(srgbRed: 0xD8 / 255.0, green: 0xD8 / 255.0, blue: 0xD8 / 255.0, alpha: 1)
    let charcoal = NSColor(srgbRed: 0x3F / 255.0, green: 0x43 / 255.0, blue: 0x45 / 255.0, alpha: 1)
    light.setFill(); shape.fill()
    NSGraphicsContext.current?.restoreGraphicsState()
    drawLogo(.idle, t: 0, level: 0, in: body.insetBy(dx: 130, dy: 130), color: charcoal, stroke: 1.4)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}

// ---------------------------------------------------------------- shared state for the menu bar
func post(_ obj: [String: Any]) {
    serviceQueue.async {
        if askService(obj, timeout: 3) == nil, obj["type"] as? String != "dictate" {
            // fire-and-forget messages get no reply; nil is normal. Log only if the socket is missing.
            if !FileManager.default.fileExists(atPath: sockPath) { log("service not running: \(obj["type"] ?? "")") }
        }
    }
}

func ago(_ t: Double) -> String {
    let s = max(0, Date().timeIntervalSince1970 - t)
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m" }
    return "\(Int(s / 3600))h"
}

func spokenName(_ p: String) -> String { p.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ") }

final class Store: ObservableObject {
    @Published var status: [String: Any] = [:]
    @Published var history: [[String: Any]] = []
    @Published var dictations: [[String: Any]] = []
    @Published var micLevel: CGFloat = 0
    @Published var keysAllowed = true    // Input Monitoring: without it, holding ⌃⌥ can't be seen
    var stamps: [String: Date] = [:]

    func readJSON(_ path: String) -> Any? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    /// Re-read a file only when it changed. Returns true if anything was reloaded.
    @discardableResult
    func poll() -> Bool {
        var changed = false
        for p in [statusPath, historyPath, dictationsPath] {
            let m = (try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date) ?? .distantPast
            if stamps[p] != m {
                stamps[p] = m; changed = true
                if p == statusPath { status = readJSON(p) as? [String: Any] ?? [:] }
                else if p == historyPath { history = readJSON(p) as? [[String: Any]] ?? [] }
                else { dictations = readJSON(p) as? [[String: Any]] ?? [] }
            }
        }
        return changed
    }

    func s(_ k: String) -> String { status[k] as? String ?? "" }
    func b(_ k: String) -> Bool { status[k] as? Bool ?? false }
    func i(_ k: String) -> Int { status[k] as? Int ?? 0 }
    var now: [String: Any]? { status["now"] as? [String: Any] }
    var queue: [[String: Any]] { status["queue"] as? [[String: Any]] ?? [] }
    var sessions: [[String: Any]] { status["sessions"] as? [[String: Any]] ?? [] }
    var muted: [String] { status["muted"] as? [String] ?? [] }
    var speed: Double { status["speed"] as? Double ?? 1.1 }
    var waiting: Int { i("waiting") + i("held") }
    var voiceOn: Bool { status["voice_enabled"] as? Bool ?? true }
    var dictationOn: Bool { status["dictation_enabled"] as? Bool ?? true }

    func iconState(dictating: PillMode?, pillVisible: Bool) -> IconState {
        if pillVisible, let d = dictating { return d == .processing ? .processing : .listening }
        if b("in_call") { return .call }
        if !s("speaking").isEmpty { return .speaking }
        if b("focus") { return .focus }
        return .idle
    }
}

// ---------------------------------------------------------------- the panel (left click)
struct Card<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

struct IconButton: View {
    let symbol: String, help: String
    var on = false
    let action: () -> Void
    @State var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 24)
                .foregroundStyle(on ? Color.accentColor : Color.primary.opacity(0.85))
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hover ? 0.12 : (on ? 0.08 : 0))))
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
}

struct SectionTitle: View {
    let text: String
    var trailing: String = ""
    var body: some View {
        HStack {
            Text(text.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).kerning(0.6)
            Spacer()
            if !trailing.isEmpty { Text(trailing).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
        }
        .padding(.horizontal, 4)
    }
}

struct LogoMark: View {
    let state: IconState
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state == .idle || state == .focus)) { tl in
            Image(nsImage: logoImage(state, t: tl.date.timeIntervalSinceReferenceDate, level: 0.6))
                .renderingMode(.template)
                .resizable()
                .frame(width: 20, height: 20)
        }
    }
}

struct NowPlaying: View {
    @ObservedObject var store: Store
    let now: [String: Any]
    var body: some View {
        let sents = now["sentences"] as? [String] ?? []
        let idx = now["index"] as? Int ?? 0
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform").foregroundStyle(Color.accentColor).symbolEffect(.variableColor.iterative, isActive: true)
                    Text(now["who"] as? String ?? "").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    if let v = now["voice"] as? String, !v.isEmpty {
                        Text(v).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                }
                Text(highlighted(sents, idx))
                    .font(.system(size: 12.5))
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(.easeOut(duration: 0.2), value: idx)
                GeometryReader { g in
                    let frac = CGFloat(min(idx + 1, max(1, sents.count))) / CGFloat(max(1, sents.count))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule().fill(Color.accentColor).frame(width: g.size.width * frac)
                    }
                }
                .frame(height: 3)
                .animation(.easeInOut(duration: 0.35), value: idx)
                HStack(spacing: 2) {
                    IconButton(symbol: "forward.fill", help: "Skip  ⌃⌥S") { post(["type": "skip"]) }
                    IconButton(symbol: "stop.fill", help: "Stop and clear  ⌃⌥X") { post(["type": "stop"]) }
                    if (now["kind"] as? String) == "reply" {
                        IconButton(symbol: "text.alignleft", help: "Read the full reply  ⌃⌥R") { post(["type": "more"]) }
                    }
                    IconButton(symbol: "arrow.counterclockwise", help: "Replay  ⌃⌥L") { post(["type": "replay"]) }
                    Spacer()
                    if !((now["pane"] as? String) ?? "").isEmpty {
                        IconButton(symbol: "arrow.up.forward.app", help: "Jump to session  ⌃⌥J") { post(["type": "jump"]) }
                    }
                }
            }
        }
    }

    func highlighted(_ s: [String], _ idx: Int) -> AttributedString {
        // show the current sentence and what is around it; the current one is full strength
        let lo = max(0, idx - 1), hi = min(s.count, idx + 3)
        var out = AttributedString()
        for (k, sent) in s[lo..<hi].enumerated() {
            var a = AttributedString(sent + " ")
            a.foregroundColor = (lo + k == idx) ? .primary : .secondary
            out += a
        }
        return out
    }
}

struct QueueRow: View {
    let q: [String: Any]
    @State var hover = false
    var body: some View {
        let kind = q["kind"] as? String ?? ""
        let (sym, color): (String, Color) = {
            switch kind {
            case "alert", "question": return ("bell.fill", .orange)
            case "error": return ("exclamationmark.triangle.fill", .red)
            case "subagent": return ("person.2.fill", .secondary)
            case "notice": return ("info.circle.fill", .secondary)
            default: return ("text.bubble.fill", .accentColor)
            }
        }()
        HStack(spacing: 8) {
            Image(systemName: sym).font(.system(size: 11)).foregroundStyle(color).frame(width: 16)
            Text(q["who"] as? String ?? kind).font(.system(size: 12.5)).lineLimit(1)
            if q["held"] as? Bool ?? false {
                Text("held").font(.system(size: 9.5, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.1))).foregroundStyle(.secondary)
            }
            Spacer()
            if hover {
                IconButton(symbol: "play.fill", help: "Play now") { post(["type": "queue_play", "id": q["id"] as? Int ?? 0]) }
                IconButton(symbol: "xmark", help: "Drop") { post(["type": "queue_drop", "id": q["id"] as? Int ?? 0]) }
            } else {
                Text(ago(q["added"] as? Double ?? 0)).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .frame(height: 26)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        .onHover { hover = $0 }
    }
}

struct SessionRow: View {
    let s: [String: Any]
    let muted: Bool
    @State var hover = false
    @State var pulse = false
    var body: some View {
        let state = s["state"] as? String ?? ""
        let color: Color = ["working": .blue, "needs_you": .orange, "error": .red, "unheard": .accentColor][state] ?? Color.secondary.opacity(0.5)
        let label = ["working": "working", "needs_you": "needs you", "error": "error", "unheard": "new", "done": "heard"][state] ?? state
        let project = s["project"] as? String ?? ""
        Button {
            post(["type": "session_jump", "session": s["session"] as? String ?? ""])
            NotificationCenter.default.post(name: .closePanel, object: nil)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Circle().fill(color).frame(width: 7, height: 7).padding(.top, 5)
                    .scaleEffect(state == "working" && pulse ? 1.35 : 1)
                    .opacity(state == "working" && pulse ? 0.55 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(spokenName(project)).font(.system(size: 12.5, weight: .semibold))
                        if let t = s["title"] as? String, !t.isEmpty {
                            Text(t).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                        if muted { Image(systemName: "speaker.slash.fill").font(.system(size: 9)).foregroundStyle(.tertiary) }
                    }
                    .lineLimit(1)
                    if let l = s["line"] as? String, !l.isEmpty {
                        Text(l).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if hover {
                    IconButton(symbol: muted ? "speaker.wave.2" : "speaker.slash", help: muted ? "Unmute \(project)" : "Mute \(project)") {
                        post(muted ? ["type": "unmute", "project": project] : ["type": "mute", "project": project])
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(label).font(.system(size: 10.5, weight: .medium)).foregroundStyle(color)
                        Text(ago(s["time"] as? Double ?? 0)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        }
        .buttonStyle(.plain)
        .help("Jump to this session")
        .onHover { hover = $0 }
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true } }
    }
}

struct RecentRow: View {
    let h: [String: Any]
    @Binding var open: Int?
    @State var hover = false
    var body: some View {
        let id = h["id"] as? Int ?? 0
        let spoken = h["spoken"] as? String ?? ""
        let full = h["full"] as? String ?? spoken
        let expanded = open == id
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(h["time"] as? String ?? "").font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(h["who"] as? String ?? "").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(spoken).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 1).fixedSize(horizontal: false, vertical: expanded)
                }
                Spacer(minLength: 0)
            }
            if expanded {
                HStack(spacing: 2) {
                    IconButton(symbol: "play.fill", help: "Play again") { post(["type": "history_play", "id": id]) }
                    if (h["kind"] as? String) == "reply" && full != spoken {
                        IconButton(symbol: "text.alignleft", help: "Play the full reply") { post(["type": "history_full", "id": id]) }
                    }
                    IconButton(symbol: "doc.text.magnifyingglass", help: "Read in a window") {
                        NotificationCenter.default.post(name: .openReader, object: h)
                    }
                    IconButton(symbol: "doc.on.doc", help: "Copy text") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(full, forType: .string)
                    }
                    if !((h["pane"] as? String) ?? "").isEmpty {
                        IconButton(symbol: "arrow.up.forward.app", help: "Jump to session") { post(["type": "history_jump", "id": id]) }
                    }
                }
                .padding(.leading, 40)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(expanded ? 0.06 : (hover ? 0.05 : 0))))
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.spring(duration: 0.28, bounce: 0.1)) { open = expanded ? nil : id } }
    }
}

extension Notification.Name {
    static let closePanel = Notification.Name("cv.closePanel")
    static let openReader = Notification.Name("cv.openReader")
}

func appName(_ bundleID: String) -> String {
    guard !bundleID.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return "" }
    return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
}

struct DictationRow: View {
    let d: [String: Any]
    @Binding var open: Int?
    @State var hover = false
    @State var copied = false
    var body: some View {
        let id = d["id"] as? Int ?? 0
        let text = d["text"] as? String ?? ""
        let raw = d["raw"] as? String ?? ""
        let ok = d["ok"] as? Bool ?? false
        let expanded = open == id
        let (sym, place): (String, String) = {
            if !ok { return ("exclamationmark.circle", (d["error"] as? String).map { "Failed: \($0)" } ?? "Failed") }
            let target = d["target"] as? String ?? ""
            switch d["action"] as? String ?? "" {
            case "reply": return ("arrowshape.turn.up.left", "Sent to \(target.isEmpty ? "the session" : target)")
            case "pane": return ("terminal", target.isEmpty ? "Typed into the terminal" : "Typed into \(target)")
            case "copy": return ("doc.on.clipboard", "Copied: press ⌘V to paste")
            default:
                let a = appName(d["app"] as? String ?? "")
                return ("doc.on.clipboard", a.isEmpty ? "Pasted" : "Pasted into \(a)")
            }
        }()
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(d["time"] as? String ?? "").font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ok ? text : (raw.isEmpty ? "Nothing typed" : raw))
                        .font(.system(size: 12.5)).foregroundStyle(ok ? .primary : .secondary)
                        .lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: expanded)
                    HStack(spacing: 4) {
                        Image(systemName: sym).font(.system(size: 9.5))
                        Text(place).lineLimit(1)
                        if let s = d["secs"] as? Double { Text("· \(String(format: "%.1f", s)) s").foregroundStyle(.tertiary) }
                    }
                    .font(.system(size: 10.5)).foregroundStyle(ok ? Color.secondary : Color.red.opacity(0.85))
                }
                Spacer(minLength: 0)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if ok && !raw.isEmpty && raw != text {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("WHAT IT HEARD").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.tertiary).kerning(0.5)
                            Text(raw).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 2) {
                        IconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy the text") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(ok ? text : raw, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                        }
                        if ok && !raw.isEmpty && raw != text {
                            IconButton(symbol: "text.quote", help: "Copy what it heard, before cleanup") {
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(raw, forType: .string)
                            }
                        }
                    }
                }
                .padding(.leading, 40)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(expanded ? 0.06 : (hover ? 0.05 : 0))))
        .onHover { hover = $0 }
        .onTapGesture { withAnimation(.spring(duration: 0.28, bounce: 0.1)) { open = expanded ? nil : id } }
    }
}

struct Dashboard: View {
    @ObservedObject var store: Store
    @ObservedObject var pill: PillModel
    @State var search = ""
    @State var open: Int? = nil
    @State var tab = 0                 // 0 = Voice, 1 = Dictation
    @State var dsearch = ""
    @State var dopen: Int? = nil
    @Namespace var ns

    /// The tab shown: Voice by default; only the installed part when just one is.
    var shown: Int { !store.voiceOn ? 1 : (!store.dictationOn ? 0 : tab) }

    var stateLine: String {
        if pill.visible, pill.mode == .listening { return "Listening…" }
        if pill.visible, pill.mode == .processing { return "Writing what you said…" }
        if !store.voiceOn { return store.dictations.isEmpty ? "Hold ⌃⌥ and talk" : "\(dictatedToday) dictation\(dictatedToday == 1 ? "" : "s") today" }
        if store.b("in_call") { return "On a call · holding speech" }
        if !store.s("speaking").isEmpty { return "Speaking · \(store.s("speaking"))" }
        if store.b("focus") { return "Focus · only what needs you" }
        let u = store.i("unheard")
        return u > 0 ? "\(u) unheard" : "All caught up"
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if store.voiceOn && store.dictationOn {
                tabBar.padding(.horizontal, 12).padding(.bottom, 10)
            }
            Divider().opacity(0.5)
            ScrollView {
                if shown == 1 { dictationTab } else { voiceTab }
            }
            Divider().opacity(0.5)
            footer.padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 380, height: 580)
    }

    var tabBar: some View {
        HStack(spacing: 2) {
            ForEach([(0, "Voice", "speaker.wave.2"), (1, "Dictation", "mic")], id: \.0) { t in
                Button {
                    withAnimation(.spring(duration: 0.28, bounce: 0.12)) { tab = t.0 }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: t.2).font(.system(size: 10.5, weight: .semibold))
                        Text(t.1).font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .foregroundStyle(shown == t.0 ? Color.primary : Color.secondary)
                    .background {
                        if shown == t.0 {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.1))
                                .matchedGeometryEffect(id: "tab", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    var voiceTab: some View {
                VStack(alignment: .leading, spacing: 14) {
                    if let now = store.now {
                        NowPlaying(store: store, now: now).transition(.opacity.combined(with: .scale(scale: 0.97)))
                    } else {
                        idleCard
                    }
                    if !store.queue.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            SectionTitle(text: "Up next", trailing: "\(store.queue.count)")
                            ForEach(Array(store.queue.enumerated()), id: \.offset) { _, q in QueueRow(q: q) }
                        }
                    }
                    if !store.sessions.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            SectionTitle(text: "Sessions", trailing: "\(store.sessions.count)")
                            ForEach(Array(store.sessions.enumerated()), id: \.offset) { _, s in
                                SessionRow(s: s, muted: store.muted.contains(s["project"] as? String ?? ""))
                            }
                        }
                    }
                    recent
                }
                .padding(12)
                .animation(.spring(duration: 0.3, bounce: 0.08), value: store.now?["text"] as? String)
    }

    var dictatedToday: Int {
        let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return store.dictations.filter { ($0["ts"] as? Double ?? 0) >= start && ($0["ok"] as? Bool ?? false) }.count
    }

    var dictationTab: some View {
        let q = dsearch.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = store.dictations.filter { d in
            q.isEmpty || ["text", "raw"].contains { ((d[$0] as? String) ?? "").lowercased().contains(q) }
        }
        let live = pill.visible && (pill.mode == .listening || pill.mode == .processing)
        return VStack(alignment: .leading, spacing: 14) {
            Card {
                HStack(spacing: 10) {
                    Image(systemName: live ? "waveform" : "mic.fill").font(.system(size: 17))
                        .foregroundStyle(live ? Color.accentColor : .secondary)
                        .symbolEffect(.variableColor.iterative, isActive: live)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(live ? (pill.mode == .listening ? "Listening…" : "Writing what you said…") : "Hold ⌃⌥ and talk")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(store.voiceOn ? "Add ⇧ to send it to the session that last spoke" : "Release to type it where your cursor is")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(dictatedToday)").font(.system(size: 17, weight: .semibold).monospacedDigit()).contentTransition(.numericText())
                        Text("today").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SectionTitle(text: "What you said")
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                        TextField("Search", text: $dsearch).textFieldStyle(.plain).font(.system(size: 11.5))
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                    .frame(width: 150)
                }
                if rows.isEmpty {
                    Text(store.dictations.isEmpty ? "Nothing dictated yet. Hold ⌃⌥ anywhere and speak." : "No matches.")
                        .font(.system(size: 11.5)).foregroundStyle(.tertiary).padding(8)
                }
                ForEach(rows.indices, id: \.self) { i in DictationRow(d: rows[i], open: $dopen) }
            }
        }
        .padding(12)
        .animation(.spring(duration: 0.3, bounce: 0.08), value: store.dictations.first?["id"] as? Int)
    }

    var header: some View {
        HStack(spacing: 10) {
            LogoMark(state: store.iconState(dictating: pill.mode, pillVisible: pill.visible))
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cowbell").font(.system(size: 13.5, weight: .semibold))
                Text(stateLine).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    .contentTransition(.opacity).animation(.easeOut(duration: 0.2), value: stateLine)
            }
            Spacer()
            if store.voiceOn { voiceControls }
        }
    }

    var voiceControls: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                IconButton(symbol: "minus", help: "Slower  ⌃⌥-") { post(["type": "slower"]) }
                Text(String(format: "%.1f×", store.speed)).font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .frame(width: 34).contentTransition(.numericText())
                IconButton(symbol: "plus", help: "Faster  ⌃⌥=") { post(["type": "faster"]) }
            }
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            IconButton(symbol: store.b("focus") ? "moon.fill" : "moon", help: "Focus mode: only what needs you  ⌃⌥F",
                       on: store.b("focus")) { post(["type": "focus"]) }
        }
    }

    var idleCard: some View {
        Card {
            HStack(spacing: 10) {
                Image(systemName: store.b("in_call") ? "phone.fill" : "checkmark.circle")
                    .font(.system(size: 18)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.b("in_call") ? "Holding speech during your call" : "Nothing playing").font(.system(size: 12.5, weight: .medium))
                    Text(store.i("unheard") > 0 ? "\(store.i("unheard")) session\(store.i("unheard") == 1 ? "" : "s") with something you haven't heard"
                                                : (store.dictationOn ? "Hold ⌃⌥ anywhere to talk" : "Replies are read aloud as they finish"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                if store.i("unheard") > 0 {
                    Button("Catch me up") { post(["type": "catchup"]) }.controlSize(.small)
                } else {
                    IconButton(symbol: "arrow.counterclockwise", help: "Replay the last reply  ⌃⌥L") { post(["type": "replay"]) }
                }
            }
        }
    }

    var recent: some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = store.history.filter { h in
            q.isEmpty || ["who", "spoken", "full"].contains { ((h[$0] as? String) ?? "").lowercased().contains(q) }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionTitle(text: "Recent")
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                    TextField("Search", text: $search).textFieldStyle(.plain).font(.system(size: 11.5))
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .frame(width: 150)
            }
            if rows.isEmpty {
                Text(store.history.isEmpty ? "Nothing said yet." : "No matches.").font(.system(size: 11.5)).foregroundStyle(.tertiary).padding(8)
            }
            ForEach(rows.indices, id: \.self) { i in RecentRow(h: rows[i], open: $open) }
        }
    }

    var footer: some View {
        HStack(spacing: 2) {
            if store.dictationOn && !store.keysAllowed {
                Button("Allow Input Monitoring to hold ⌃⌥") { NSWorkspace.shared.open(inputMonitoringSettings) }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                    .help("macOS hides held keys from Cowbell until it's allowed. Add Cowbell in Privacy & Security → Input Monitoring.")
            } else {
                Text(!store.dictationOn ? "⌃⌥S skip · ⌃⌥L replay" : (store.voiceOn ? "⌃⌥ hold to talk · ⌃⌥⇧ reply" : "⌃⌥ hold to talk"))
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            Spacer()
            if store.voiceOn {
                IconButton(symbol: "text.bubble", help: "Catch me up  ⌃⌥C") { post(["type": "catchup"]) }
            }
            IconButton(symbol: "doc.plaintext", help: "Open the log") { NSWorkspace.shared.open(URL(fileURLWithPath: logPath)) }
            IconButton(symbol: "gearshape", help: "Open settings (config.json)") { NSWorkspace.shared.open(URL(fileURLWithPath: configPath)) }
        }
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// ---------------------------------------------------------------- menu bar
// Left click: the panel. Right click: the classic menu (fast, keyboard-friendly).
final class Menu: NSObject, NSMenuDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let store = Store()
    let reader = Reader()
    let menu = NSMenu()
    var panel: FloatingPanel?
    var monitor: Any?
    var anim: Timer?
    var lastIcon: IconState?
    var lastBadge = -1
    weak var ptt: PushToTalk?
    var status: [String: Any] { store.status }

    override init() {
        super.init()
        menu.delegate = self
        if let b = item.button {
            b.target = self
            b.action = #selector(clicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.imagePosition = .imageLeft
        }
        NotificationCenter.default.addObserver(forName: .closePanel, object: nil, queue: .main) { [weak self] _ in self?.closePanel() }
        NotificationCenter.default.addObserver(forName: .openReader, object: nil, queue: .main) { [weak self] n in
            guard let h = n.object as? [String: Any] else { return }
            self?.closePanel()
            let spoken = h["spoken"] as? String ?? ""
            self?.reader.open(title: "\(h["time"] as? String ?? "")  \(h["who"] as? String ?? "")", spoken: spoken, full: h["full"] as? String ?? spoken)
        }
        store.poll()
        refresh(force: true)
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.store.poll() || self.currentIcon() != self.lastIcon { self.refresh() }
        }
    }

    var dictation: PillModel? { ptt?.pill.model }

    func currentIcon() -> IconState {
        store.iconState(dictating: dictation?.mode, pillVisible: dictation?.visible ?? false)
    }

    /// Update the icon; animated states redraw at 15 fps, idle ones only when they change.
    func refresh(force: Bool = false) {
        let s = currentIcon()
        let badge = store.waiting
        guard let b = item.button else { return }
        if badge != lastBadge {
            lastBadge = badge
            b.attributedTitle = badge > 0
                ? NSAttributedString(string: " \(badge)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)])
                : NSAttributedString(string: "")
        }
        if s != lastIcon || force {
            lastIcon = s
            anim?.invalidate(); anim = nil
            b.image = logoImage(s)
            if [.speaking, .listening, .processing].contains(s) {
                anim = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                    guard let self, let b = self.item.button else { return }
                    let st = self.currentIcon()
                    if st != self.lastIcon { self.refresh(); return }
                    let lvl = self.dictation?.env ?? 0
                    b.image = logoImage(st, t: Date().timeIntervalSinceReferenceDate, level: lvl)
                }
            }
        }
    }

    @objc func clicked(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        if ev?.type == .rightMouseUp || ev?.modifierFlags.contains(.control) == true {
            closePanel()
            item.menu = menu
            sender.performClick(nil)
            item.menu = nil
        } else {
            panel?.isVisible == true ? closePanel() : openPanel()
        }
    }

    // ---- panel
    func openPanel() {
        store.poll()
        let size = NSSize(width: 380, height: 580)
        if panel == nil {
            let p = FloatingPanel(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isReleasedWhenClosed = false
            p.delegate = self
            let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            fx.material = .popover
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.maskImage = NSImage(size: size, flipped: false) { r in
                NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14).fill(); return true
            }
            let dash = ptt.map { Dashboard(store: store, pill: $0.pill.model) } ?? Dashboard(store: store, pill: PillModel())
            let host = NSHostingView(rootView: dash)
            host.sizingOptions = []
            host.frame = fx.bounds
            host.autoresizingMask = [.width, .height]
            fx.addSubview(host)
            p.contentView = fx
            panel = p
        }
        guard let p = panel, let bw = item.button?.window else { return }
        let screen = bw.screen ?? NSScreen.main!
        var x = bw.frame.midX - size.width / 2
        x = min(max(x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        let y = bw.frame.minY - size.height - 6
        p.setFrame(NSRect(x: x, y: y + 8, width: size.width, height: size.height), display: false)
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        p.invalidateShadow()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            p.animator().alphaValue = 1
            p.animator().setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }
        item.button?.highlight(true)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.closePanel() }
    }

    func closePanel() {
        guard let p = panel, p.isVisible else { return }
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        item.button?.highlight(false)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            p.animator().alphaValue = 0
        }, completionHandler: { p.orderOut(nil) })
    }

    func windowDidResignKey(_ notification: Notification) { closePanel() }

    // ---- classic menu (right click)
    @discardableResult
    func add(_ menu: NSMenu, _ title: String, _ cmd: [String], key: String = "", on: Bool = false) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: key)
        if !key.isEmpty { mi.keyEquivalentModifierMask = [.control, .option] }
        mi.target = self
        mi.representedObject = cmd
        mi.state = on ? .on : .off
        menu.addItem(mi)
        return mi
    }

    func info(_ menu: NSMenu, _ title: String) {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        menu.addItem(mi)
    }

    func short(_ s: String, _ n: Int) -> String {
        let one = s.replacingOccurrences(of: "\n", with: " ")
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        store.poll()
        menu.removeAllItems()
        let speaking = store.s("speaking")
        let focus = store.b("focus")
        let last = store.s("last")
        let lastProject = store.s("last_project")
        let muted = store.muted

        info(menu, speaking.isEmpty ? "Not speaking" : "Speaking: \(speaking)")
        info(menu, "\(store.i("waiting")) waiting" + (store.i("held") > 0 ? ", \(store.i("held")) held" : "") + ", \(store.i("unheard")) unheard")
        if store.b("in_call") { info(menu, "On a call: holding speech") }

        let hist = store.history
        if !hist.isEmpty {
            menu.addItem(.separator())
            info(menu, "Recent")
            for (i, h) in hist.enumerated() {
                let id = h["id"] as? Int ?? 0
                let spoken = h["spoken"] as? String ?? ""
                let full = h["full"] as? String ?? spoken
                let mi = NSMenuItem(title: "\(h["time"] as? String ?? "")  \(short(h["who"] as? String ?? "", 34))", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                let preview = NSMenuItem(title: short(spoken, 90), action: nil, keyEquivalent: "")
                preview.isEnabled = false
                sub.addItem(preview)
                sub.addItem(.separator())
                add(sub, "Play again", ["history_play", "\(id)"])
                if (h["kind"] as? String) == "reply" && full != spoken { add(sub, "Play full reply", ["history_full", "\(id)"]) }
                let read = NSMenuItem(title: "Read…", action: #selector(openReader(_:)), keyEquivalent: "")
                read.target = self; read.representedObject = h; sub.addItem(read)
                let copy = NSMenuItem(title: "Copy text", action: #selector(copyText(_:)), keyEquivalent: "")
                copy.target = self; copy.representedObject = full; sub.addItem(copy)
                if !((h["pane"] as? String) ?? "").isEmpty { add(sub, "Jump to session", ["history_jump", "\(id)"]) }
                mi.submenu = sub
                if i < 6 { menu.addItem(mi) } else {
                    if i == 6 { let more = NSMenuItem(title: "Older", action: nil, keyEquivalent: ""); more.submenu = NSMenu(); menu.addItem(more) }
                    menu.items.last?.submenu?.addItem(mi)
                }
            }
        }

        menu.addItem(.separator())
        add(menu, "Skip", ["skip"], key: "s")
        add(menu, "Stop and clear", ["stop"], key: "x")
        add(menu, "Read full reply", ["more"], key: "r")
        add(menu, "Replay last", ["replay"], key: "l")
        add(menu, last.isEmpty ? "Jump to session" : "Jump to \(short(last, 40))", ["jump"], key: "j")
        add(menu, "Catch me up", ["catchup"], key: "c")
        menu.addItem(.separator())
        add(menu, "Focus mode (only what needs me)", ["focus"], key: "f", on: focus)
        if !lastProject.isEmpty {
            let isMuted = muted.contains(lastProject)
            add(menu, (isMuted ? "Unmute " : "Mute ") + lastProject, isMuted ? ["unmute", lastProject] : ["mute"], key: "m")
        }
        if !muted.isEmpty {
            let sub = NSMenu()
            for p in muted { add(sub, "Unmute \(p)", ["unmute", p]) }
            let mi = NSMenuItem(title: "Muted projects (\(muted.count))", action: nil, keyEquivalent: "")
            mi.submenu = sub
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        info(menu, "Hold ⌃⌥ to dictate · ⌃⌥⇧ to reply to the last session")
        add(menu, String(format: "Faster (now %.1f)", store.speed), ["faster"], key: "=")
        add(menu, "Slower", ["slower"], key: "-")
        menu.addItem(.separator())
        let openLog = NSMenuItem(title: "Open log", action: #selector(openFile(_:)), keyEquivalent: "")
        openLog.target = self; openLog.representedObject = logPath; menu.addItem(openLog)
        let openCfg = NSMenuItem(title: "Open settings (config.json)", action: #selector(openFile(_:)), keyEquivalent: "")
        openCfg.target = self; openCfg.representedObject = configPath; menu.addItem(openCfg)
    }

    @objc func run(_ sender: NSMenuItem) {
        if let cmd = sender.representedObject as? [String] { send(cmd) }
    }

    @objc func openReader(_ sender: NSMenuItem) {
        guard let h = sender.representedObject as? [String: Any] else { return }
        let spoken = h["spoken"] as? String ?? ""
        reader.open(title: "\(h["time"] as? String ?? "")  \(h["who"] as? String ?? "")", spoken: spoken, full: h["full"] as? String ?? spoken)
    }

    @objc func copyText(_ sender: NSMenuItem) {
        guard let t = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
    }

    @objc func openFile(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }
}

// ---------------------------------------------------------------- start
let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
let menu = Menu()
let ptt = PushToTalk()
menu.ptt = ptt
ptt.isEnabled = { menu.store.dictationOn }

if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
    AVCaptureDevice.requestAccess(for: .audio) { ok in log("microphone access: \(ok)") }
}
log("microphone permission: \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) (3 = allowed)")

// Holding ⌃⌥ is seen by reading the keyboard state, which needs Input Monitoring. Without it macOS reports
// no keys held and nothing happens at all, so say so. macOS can drop the permission when the app is rebuilt.
let inputMonitoringSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
func checkInputMonitoring(atStart: Bool = false) {
    let ok = CGPreflightListenEventAccess()
    if atStart || ok != menu.store.keysAllowed {
        log(ok ? "input monitoring: allowed" : "input monitoring: NOT allowed, so holding ⌃⌥ can't be seen")
    }
    menu.store.keysAllowed = ok
    if atStart && !ok && menu.store.dictationOn {
        _ = CGRequestListenEventAccess()
        ptt.pill.show(.failed("Allow Input Monitoring to hold ⌃⌥"))
    }
}
checkInputMonitoring(atStart: true)

var lastState = false
var ticks = 0
Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
    ticks += 1
    checkInputMonitoring()
    if Date() < ptt.selfRecordingUntil { return }   // our own dictation is not a call
    let now = micInUse()
    if now != lastState {
        log(now ? "microphone in use: call_on" : "microphone free: call_off")
        send([now ? "call_on" : "call_off"])
        lastState = now
    } else if now && ticks % 10 == 0 {
        send(["call_on"])
    }
}

log("microphone in use at start: \(micInUse())")
app.run()
