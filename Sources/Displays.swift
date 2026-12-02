import ColorSync
import CoreGraphics
import Foundation
import IOKit

struct ExternalDisplay: Identifiable {
    let id: CGDirectDisplayID
    let uuid: CFUUID
    let name: String
    let modeKey: String       // ColorSync factory mode id, e.g. "HDMI HD"
    let factoryProfile: URL
}

/// Everything here only ever touches external displays; built-in screens are skipped.
enum Displays {
    private static var cls: CFString { kColorSyncDisplayDeviceClass.takeUnretainedValue() }

    static func externals() -> [ExternalDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).compactMap { d in
            guard CGDisplayIsBuiltin(d) == 0, CGDisplayMirrorsDisplay(d) == kCGNullDirectDisplay,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(d)?.takeRetainedValue(),
                  let info = ColorSyncDeviceCopyDeviceInfo(cls, uuid)?.takeRetainedValue() as? [String: Any],
                  let factory = info[kColorSyncFactoryProfiles.takeUnretainedValue() as String] as? [String: Any],
                  let def = factory[kColorSyncDeviceDefaultProfileID.takeUnretainedValue() as String] as? String,
                  let entry = factory[def] as? [String: Any],
                  let url = entry[kColorSyncDeviceProfileURL.takeUnretainedValue() as String] as? URL
            else { return nil }
            let fileName = url.deletingPathExtension().lastPathComponent
            let name = fileName.components(separatedBy: "-").first ?? "Display \(d)"
            return ExternalDisplay(id: d, uuid: uuid, name: name, modeKey: def, factoryProfile: url)
        }
    }

    static var profileDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Deep Black/Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Builds and assigns a Deep Black profile. Returns an error message, or nil on success.
    @discardableResult
    static func applyDeepBlack(_ d: ExternalDisplay, level: String, strength: ICCProfile.Strength) -> String? {
        do {
            let src = try Data(contentsOf: d.factoryProfile)
            let out = try ICCProfile.build(from: src, name: "\(d.name) Deep Black (\(level))", strength: strength)
            // Remove older generated files for this display so ColorSync never picks a stale one.
            let prefix = "\(CFUUIDCreateString(nil, d.uuid)!)-"
            for f in (try? FileManager.default.contentsOfDirectory(at: profileDir, includingPropertiesForKeys: nil)) ?? []
            where f.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: f) }
            let url = profileDir.appendingPathComponent("\(prefix)\(level).icc")
            try out.write(to: url)
            return setCustom(d, url) ? nil : "ColorSync refused the profile"
        } catch {
            return error.localizedDescription
        }
    }

    static func restoreFactory(_ d: ExternalDisplay) { _ = setCustom(d, nil) }

    private static func setCustom(_ d: ExternalDisplay, _ url: URL?) -> Bool {
        let custom: [String: Any] = [
            d.modeKey: url.map { $0 as Any } ?? kCFNull!,
            kColorSyncProfileUserScope.takeUnretainedValue() as String: kCFPreferencesCurrentUser as String,
        ]
        return ColorSyncDeviceSetCustomProfiles(cls, d.uuid, custom as CFDictionary)
    }

    /// Software dimming: scales the display's output curve (fallback when DDC is ignored).
    static func setSoftwareDim(_ d: CGDirectDisplayID, level: Double) {
        let m = Float(max(0.05, min(1, level)))
        CGSetDisplayTransferByFormula(d, 0, m, 1, 0, m, 1, 0, m, 1)
    }

    static func softwareDimMatches(_ d: CGDirectDisplayID, level: Double) -> Bool {
        var rMin: Float = 0, rMax: Float = 0, rG: Float = 0, gMin: Float = 0, gMax: Float = 0, gG: Float = 0, bMin: Float = 0, bMax: Float = 0, bG: Float = 0
        guard CGGetDisplayTransferByFormula(d, &rMin, &rMax, &rG, &gMin, &gMax, &gG, &bMin, &bMax, &bG) == .success else { return false }
        return abs(Double(rMax) - max(0.05, min(1, level))) < 0.01
    }

    static func clearSoftwareDim() { CGDisplayRestoreColorSyncSettings() }
}

// MARK: - Built-in brightness (DisplayServices, private but long-standing)

enum BuiltinBrightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private static let getFn: GetFn? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let sym = dlsym(h, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetFn.self)
    }()

    static var builtinID: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    /// 0...1, or nil when the lid is closed / unavailable.
    static func read() -> Double? {
        guard let f = getFn, let id = builtinID else { return nil }
        var v: Float = -1
        return f(id, &v) == 0 && v >= 0 ? Double(v) : nil
    }
}

// MARK: - DDC/CI over Apple silicon's IOAVService (private, used by MonitorControl/m1ddc)

@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chip: UInt32, _ address: UInt32, _ buf: UnsafeMutableRawPointer, _ len: UInt32) -> IOReturn

enum DDC {
    /// One AV service per external display connection.
    static func externalServices() -> [CFTypeRef] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [CFTypeRef] = []
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            let loc = IORegistryEntryCreateCFProperty(s, "Location" as CFString, nil, 0)?.takeRetainedValue() as? String
            if loc == "External", let av = IOAVServiceCreateWithService(nil, s)?.takeRetainedValue() { out.append(av) }
        }
        return out
    }

    /// Sets VCP 0x10 (brightness), 0...100.
    static func setBrightness(_ value: Int, on service: CFTypeRef) {
        let v = UInt16(max(0, min(100, value)))
        var d: [UInt8] = [0x84, 0x03, 0x10, UInt8(v >> 8), UInt8(v & 0xff), 0]
        d[5] = 0x6E ^ 0x51 ^ d[0] ^ d[1] ^ d[2] ^ d[3] ^ d[4]
        for _ in 0..<2 {   // displays occasionally drop a packet; sending twice is the usual practice
            usleep(10_000)
            _ = IOAVServiceWriteI2C(service, 0x37, 0x51, &d, UInt32(d.count))
        }
    }
}
