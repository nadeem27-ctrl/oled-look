import Foundation

/// Builds a "Deep Black" variant of a simple matrix/gamma display profile.
/// It changes what the profile tells ColorSync about the panel so macOS outputs
/// crushed near-blacks, darker shadows and slightly more saturated colors.
enum ICCProfile {
    struct Strength {
        let crush: Double       // linear light below this is sent as pure black
        let gammaScale: Double  // < 1 claims a flatter curve -> darker shadows/mids
        let saturation: Double  // primaries claimed this much less saturated -> more vivid output
    }

    enum BuildError: Error, LocalizedError {
        case unsupported(String)
        var errorDescription: String? { if case .unsupported(let s) = self { return s }; return nil }
    }

    static func build(from source: Data, name: String, strength: Strength) throws -> Data {
        let b = [UInt8](source)
        guard b.count > 132 else { throw BuildError.unsupported("profile too small") }
        func u32(_ o: Int) -> UInt32 { UInt32(b[o]) << 24 | UInt32(b[o + 1]) << 16 | UInt32(b[o + 2]) << 8 | UInt32(b[o + 3]) }
        func s15(_ o: Int) -> Double { Double(Int32(bitPattern: u32(o))) / 65536 }

        var tags: [String: [UInt8]] = [:]
        var order: [String] = []
        for i in 0..<Int(u32(128)) {
            let e = 132 + 12 * i
            let sig = String(bytes: b[e..<e + 4], encoding: .ascii) ?? "????"
            let off = Int(u32(e + 4)), size = Int(u32(e + 8))
            guard off + size <= b.count else { throw BuildError.unsupported("corrupt tag table") }
            tags[sig] = Array(b[off..<off + size])
            order.append(sig)
        }
        guard let trc = tags["rTRC"], trc.count >= 16, String(bytes: trc[0..<4], encoding: .ascii) == "para",
              trc[8] == 0, trc[9] == 0, tags["rXYZ"] != nil, tags["gXYZ"] != nil, tags["bXYZ"] != nil
        else { throw BuildError.unsupported("this display's profile isn't a simple gamma profile") }
        let gamma = Double(Int32(bitPattern: UInt32(trc[12]) << 24 | UInt32(trc[13]) << 16 | UInt32(trc[14]) << 8 | UInt32(trc[15]))) / 65536

        func xyz(_ t: [UInt8]) -> [Double] {
            (0..<3).map { j in
                let o = 8 + 4 * j
                return Double(Int32(bitPattern: UInt32(t[o]) << 24 | UInt32(t[o + 1]) << 16 | UInt32(t[o + 2]) << 8 | UInt32(t[o + 3]))) / 65536
            }
        }
        let keys = ["rXYZ", "gXYZ", "bXYZ"]
        let prim = keys.map { xyz(tags[$0]!) }
        let white = (0..<3).map { j in prim.reduce(0) { $0 + $1[j] } }
        let wn = white.map { $0 / white[1] }
        let s = strength.saturation
        for (k, p) in zip(keys, prim) {   // pull each primary toward white at equal luminance
            tags[k] = xyzTag((0..<3).map { j in (1 - s) * p[j] + s * p[1] * wn[j] })
        }
        tags["desc"] = mluc(name)
        let curve = curv(gamma: gamma, strength: strength)
        tags["rTRC"] = curve; tags["gTRC"] = curve; tags["bTRC"] = curve

        var final = ["desc", "cprt", "wtpt", "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC", "chad"].filter { tags[$0] != nil }
        final += order.filter { !final.contains($0) }

        let base = 128 + 4 + 12 * final.count
        var data: [UInt8] = []
        var table: [(String, Int, Int)] = []
        var shared: [[UInt8]: (Int, Int)] = [:]
        for sig in final {
            let blob = tags[sig]!
            if let hit = shared[blob] { table.append((sig, hit.0, hit.1)); continue }
            let off = base + data.count
            shared[blob] = (off, blob.count)
            table.append((sig, off, blob.count))
            data += blob + [UInt8](repeating: 0, count: (4 - blob.count % 4) % 4)
        }
        var body = be32(UInt32(final.count))
        for (sig, off, size) in table { body += Array(sig.utf8) + be32(UInt32(off)) + be32(UInt32(size)) }
        body += data
        var header = Array(b[0..<128])
        header.replaceSubrange(0..<4, with: be32(UInt32(128 + body.count)))
        header.replaceSubrange(84..<100, with: [UInt8](repeating: 0, count: 16)) // profile ID is optional
        return Data(header + body)
    }

    private static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    private static func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xff)] }
    private static func s15Fixed(_ x: Double) -> [UInt8] { be32(UInt32(bitPattern: Int32((x * 65536).rounded()))) }

    private static func xyzTag(_ v: [Double]) -> [UInt8] { Array("XYZ ".utf8) + [0, 0, 0, 0] + v.flatMap(s15Fixed) }

    private static func mluc(_ text: String) -> [UInt8] {
        let t = text.utf16.flatMap { be16($0) }
        var out: [UInt8] = Array("mluc".utf8)
        out += [0, 0, 0, 0]
        out += be32(1)
        out += be32(12)
        out += Array("enUS".utf8)
        out += be32(UInt32(t.count))
        out += be32(28)
        out += t
        return out
    }

    private static func curv(gamma: Double, strength: Strength) -> [UInt8] {
        let n = 1024
        var out = Array("curv".utf8) + [0, 0, 0, 0] + be32(UInt32(n)) + be16(0)
        for i in 1..<n {
            let v = Double(i) / Double(n - 1)
            let y = strength.crush + (1 - strength.crush) * pow(v, gamma * strength.gammaScale)
            out += be16(UInt16(min(65535, (y * 65535).rounded())))
        }
        return out
    }
}
