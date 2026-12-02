import AppKit
import Foundation
import ServiceManagement

final class AppState: ObservableObject {
    enum Level: String, CaseIterable, Identifiable {
        case mild = "Mild", medium = "Medium", strong = "Strong"
        var id: String { rawValue }
        var strength: ICCProfile.Strength {
            switch self {
            case .mild: return .init(crush: 0.0025, gammaScale: 0.92, saturation: 0.06)
            case .medium: return .init(crush: 0.004, gammaScale: 0.89, saturation: 0.09)
            case .strong: return .init(crush: 0.006, gammaScale: 0.86, saturation: 0.12)
            }
        }
    }

    enum Method: String, CaseIterable, Identifiable {
        case hardware = "Monitor backlight", software = "Software dimming"
        var id: String { rawValue }
    }

    private let defaults = UserDefaults.standard

    @Published var oledOn: Bool { didSet { guard oledOn != oldValue else { return }; defaults.set(oledOn, forKey: "oledOn"); applyProfiles() } }
    @Published var level: Level { didSet { guard level != oldValue else { return }; defaults.set(level.rawValue, forKey: "level"); applyProfiles() } }
    @Published var syncOn: Bool { didSet { guard syncOn != oldValue else { return }; defaults.set(syncOn, forKey: "syncOn"); if !syncOn { Displays.clearSoftwareDim() }; pushBrightness(force: true, resend: true) } }
    @Published var method: Method {
        didSet { guard method != oldValue else { return }; defaults.set(method.rawValue, forKey: "method"); if method == .hardware { Displays.clearSoftwareDim() }; pushBrightness(force: true, resend: true) }
    }
    // Darkest: 0...90, Brightest: 10...100 (separate slider ranges; mapping sorts them, so they never fight).
    @Published var low: Double { didSet { guard low != oldValue else { return }; log("low \(oldValue) -> \(low)"); defaults.set(low, forKey: "low"); pushBrightness(force: true) } }
    @Published var high: Double { didSet { guard high != oldValue else { return }; log("high \(oldValue) -> \(high)"); defaults.set(high, forKey: "high"); pushBrightness(force: true) } }

    private func log(_ s: String) { if ProcessInfo.processInfo.environment["OLEDLOOK_DEBUG"] != nil { FileHandle.standardError.write(Data((s + "\n").utf8)) } }

    @Published private(set) var displays: [ExternalDisplay] = []
    @Published private(set) var profileError: String?
    @Published private(set) var builtinPercent: Int?
    @Published private(set) var sentPercent: Int?

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { profileError = "Open at login: \(error.localizedDescription)" }
        }
    }

    private var lastBuiltin: Double?
    private var timer: Timer?
    private let ddcQueue = DispatchQueue(label: "oledlook.ddc", qos: .userInitiated)
    private let lock = NSLock()
    private var pendingDDC: Int?
    private var ddcBusy = false
    private var ddcServices: [CFTypeRef] = []
    private var lastDDC: Int?
    private var applied: [String: String] = [:]                  // display UUID -> applied level / "factory"
    private var lastSoftware: [CGDirectDisplayID: Int] = [:]     // last software-dim percent per display
    private var screenChangeWork: DispatchWorkItem?

    init() {
        oledOn = defaults.object(forKey: "oledOn") as? Bool ?? true
        level = Level(rawValue: defaults.string(forKey: "level") ?? "") ?? .mild
        syncOn = defaults.object(forKey: "syncOn") as? Bool ?? true
        method = Method(rawValue: defaults.string(forKey: "method") ?? "") ?? .hardware
        low = min(90, max(0, defaults.object(forKey: "low") as? Double ?? 0))
        high = min(100, max(10, defaults.object(forKey: "high") as? Double ?? 100))

        // One-time request (e.g. when migrating from an older install): register "Open at login".
        if defaults.bool(forKey: "pendingOpenAtLogin") {
            defaults.removeObject(forKey: "pendingOpenAtLogin")
            try? SMAppService.mainApp.register()
        }

        refreshDisplays()
        applyProfiles()

        let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.pushBrightness(force: false) }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // macOS also sends this when *we* change a profile or gamma table, so only react when the
            // set of connected monitors really changed — otherwise we'd loop and make the screens flicker.
            guard let self else { return }
            self.log("screen parameters changed")
            self.screenChangeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let now = Set(Displays.externals().map { CFUUIDCreateString(nil, $0.uuid) as String })
                guard now != Set(self.displays.map { CFUUIDCreateString(nil, $0.uuid) as String }) else { return }
                self.log("monitors changed: \(now)")
                self.refreshDisplays()
                self.applyProfiles()
                self.pushBrightness(force: true, resend: true)
            }
            self.screenChangeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.log("wake"); self?.pushBrightness(force: true, resend: true) }
        }
        nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restoreEverything()
        }
    }

    // MARK: OLED effect

    private func refreshDisplays() {
        displays = Displays.externals()
        ddcQueue.async { [weak self] in
            let services = DDC.externalServices()
            self?.lock.lock(); self?.ddcServices = services; self?.lock.unlock()
        }
    }

    /// Only touches ColorSync for displays whose profile actually needs to change: every change makes
    /// the screen reload its colors, which is visible as a flash.
    private func applyProfiles() {
        var errors: [String] = []
        var changed = false
        let want = oledOn ? level.rawValue : "factory"
        for d in displays {
            let key = CFUUIDCreateString(nil, d.uuid) as String
            guard applied[key] != want else { continue }
            if oledOn {
                if let e = Displays.applyOLEDLook(d, level: level.rawValue, strength: level.strength) { errors.append("\(d.name): \(e)"); continue }
            } else {
                Displays.restoreFactory(d)
            }
            applied[key] = want
            changed = true
            log("profile \(d.name) -> \(want)")
        }
        profileError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        // A profile change resets the output curve (asynchronously). Re-apply software dimming right away,
        // then re-check a few times and fix it only if macOS reset it, so there's no bright blip.
        if changed && syncOn && method == .software {
            pushBrightness(force: true, resend: true)
            for delay in [0.05, 0.15, 0.3, 0.6, 1.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.repairSoftwareDim() }
            }
        }
    }

    // MARK: Brightness sync

    /// force: recompute even if the MacBook brightness didn't move (a setting changed).
    /// resend: also re-send an unchanged value (wake, reconnect, mode switch), since the monitor may have reset.
    private func pushBrightness(force: Bool, resend: Bool = false) {
        let b = BuiltinBrightness.read()
        let bp = b.map { Int(($0 * 100).rounded()) }
        if bp != builtinPercent { builtinPercent = bp }
        guard syncOn, let b else { return }
        if resend {
            lastSoftware.removeAll()
            lock.lock(); lastDDC = nil; lock.unlock()
        }
        if !force, let last = lastBuiltin, abs(last - b) < 0.003 { return }
        lastBuiltin = b
        let lo = min(low, high), hi = max(low, high)
        let target = lo + (hi - lo) * b
        let pct = Int(target.rounded())
        if !resend && pct == sentPercent { return }
        sentPercent = pct
        log("brightness \(method.rawValue) \(pct)%\(resend ? " (resend)" : "")")
        switch method {
        case .hardware: sendHardware(pct)
        case .software:
            for d in displays where lastSoftware[d.id] != pct {   // never re-send an unchanged level
                Displays.setSoftwareDim(d.id, level: target / 100)
                lastSoftware[d.id] = pct
            }
        }
    }

    private func repairSoftwareDim() {
        guard syncOn, method == .software else { return }
        for d in displays {
            guard let pct = lastSoftware[d.id], !Displays.softwareDimMatches(d.id, level: Double(pct) / 100) else { continue }
            log("software dim was reset on \(d.name); re-applying \(pct)%")
            Displays.setSoftwareDim(d.id, level: Double(pct) / 100)
        }
    }

    /// Coalesces rapid key presses: DDC is slow, so only the latest value is ever sent.
    private func sendHardware(_ value: Int) {
        lock.lock()
        pendingDDC = value
        let start = !ddcBusy
        ddcBusy = true
        lock.unlock()
        guard start else { return }
        ddcQueue.async { [weak self] in self?.drainDDC() }
    }

    private func drainDDC() {
        while true {
            lock.lock()
            guard let v = pendingDDC else { ddcBusy = false; lock.unlock(); return }
            pendingDDC = nil
            let services = ddcServices
            let same = v == lastDDC
            lastDDC = v
            lock.unlock()
            if same { continue }
            for s in services { DDC.setBrightness(v, on: s) }
            usleep(80_000)   // let the monitors settle; rapid key presses are coalesced meanwhile
        }
    }

    private func restoreEverything() {
        timer?.invalidate()
        for d in Displays.externals() { Displays.restoreFactory(d) }
        Displays.clearSoftwareDim()
    }
}
