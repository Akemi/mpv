/*
 * This file is part of mpv.
 *
 * mpv is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * mpv is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with mpv.  If not, see <http://www.gnu.org/licenses/>.
 */

import Cocoa

/// The native primaries and white point (CIE xy) of the ICC profile of a color space.
class ICCProfile {
    var primaries: pl_raw_primaries?

    // what the profile contains, for debugging a failed parse
    var report: String = ""

    var bytes: [UInt8] = []
    var tags: [Int: Int] = [:]

    init(colorSpace: NSColorSpace?) {
        update(colorSpace: colorSpace)
    }

    func update(colorSpace: NSColorSpace?) {
        primaries = nil
        bytes = []
        tags = [:]
        report = "no profile data"

        guard let data = colorSpace?.iccProfileData else { return }

        bytes = [UInt8](data)
        readTags()
        report = "\(bytes.count) bytes, tags [\(tags.keys.sorted().map { name($0) }.joined(separator: " "))]"
        if let white = xyz("wtpt") {
            report += String(format: ", wtpt %.4f %.4f %.4f", white[0], white[1], white[2])
        }
        primaries = parsePrimaries()
    }

    private func u32(_ offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        let hi = (Int(bytes[offset]) << 24) | (Int(bytes[offset + 1]) << 16)
        let lo = (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
        return hi | lo
    }

    private func s15Fixed16(_ offset: Int) -> Double? {
        guard let value = u32(offset) else { return nil }
        return Double(Int32(truncatingIfNeeded: value)) / 65536.0
    }

    private func fourCC(_ string: String) -> Int {
        return string.utf8.reduce(0) { ($0 << 8) | Int($1) }
    }

    private func name(_ fourCC: Int) -> String {
        let chars = [UInt8((fourCC >> 24) & 0xFF), UInt8((fourCC >> 16) & 0xFF),
                     UInt8((fourCC >> 8) & 0xFF), UInt8(fourCC & 0xFF)]
        return String(bytes: chars, encoding: .ascii) ?? "????"
    }

    /// tag table: count at 128, followed by (signature, offset, size) entries
    private func readTags() {
        guard let count = u32(128), count > 0, count < 256 else { return }

        for i in 0..<count {
            guard let signature = u32(132 + i * 12), let offset = u32(136 + i * 12) else { return }
            tags[signature] = offset
        }
    }

    // XYZType and s15Fixed16ArrayType both have an 8 byte header
    private func xyz(_ tag: String) -> [Double]? {
        guard let offset = tags[fourCC(tag)],
              let x = s15Fixed16(offset + 8),
              let y = s15Fixed16(offset + 12),
              let z = s15Fixed16(offset + 16) else { return nil }
        return [x, y, z]
    }

    /// The colorants are relative to the D50 PCS, this is the matrix that adapted them from the native
    /// white. v4 profiles have it in the chad tag. v2 profiles don't, but their media white point is the
    /// white of the display and the colorants were adapted from it (usually with Bradford).
    private func chromaticAdaptation() -> [Double]? {
        if let offset = tags[fourCC("chad")] {
            var chad: [Double] = []
            for i in 0..<9 {
                guard let value = s15Fixed16(offset + 8 + i * 4) else { return nil }
                chad.append(value)
            }
            return chad
        }

        let d50 = [0.9642, 1.0, 0.8249]
        guard let white = xyz("wtpt") else { return nil }
        // a white point that is already D50 doesn't tell us anything about the native one
        guard abs(white[0] - d50[0]) > 0.001 || abs(white[2] - d50[2]) > 0.001 else { return nil }

        let bradford = [0.8951, 0.2664, -0.1614,
                        -0.7502, 1.7135, 0.0367,
                        0.0389, -0.0685, 1.0296]
        guard let inverse = invert(bradford) else { return nil }
        let source = apply(bradford, white)
        let target = apply(bradford, d50)
        guard source.allSatisfy({ $0 > 0 }) else { return nil }

        let scale = [target[0] / source[0], 0, 0,
                     0, target[1] / source[1], 0,
                     0, 0, target[2] / source[2]]
        return multiply(inverse, multiply(scale, bradford))
    }

    private func parsePrimaries() -> pl_raw_primaries? {
        guard let red = xyz("rXYZ"), let green = xyz("gXYZ"), let blue = xyz("bXYZ"),
              let chad = chromaticAdaptation(), let inverse = invert(chad) else { return nil }

        func xy(_ v: [Double]) -> pl_cie_xy? {
            let c = apply(inverse, v)
            let sum = c[0] + c[1] + c[2]
            guard sum > 0 else { return nil }
            return pl_cie_xy(x: Float(c[0] / sum), y: Float(c[1] / sum))
        }

        let white = [red[0] + green[0] + blue[0], red[1] + green[1] + blue[1], red[2] + green[2] + blue[2]]
        guard let r = xy(red), let g = xy(green), let b = xy(blue), let w = xy(white) else { return nil }

        var prim = pl_raw_primaries(red: r, green: g, blue: b, white: w)
        return pl_primaries_valid(&prim) ? prim : nil
    }

    private func apply(_ m: [Double], _ v: [Double]) -> [Double] {
        return [m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
                m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
                m[6] * v[0] + m[7] * v[1] + m[8] * v[2]]
    }

    private func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        var result = [Double](repeating: 0, count: 9)
        for row in 0..<3 {
            for column in 0..<3 {
                for k in 0..<3 {
                    result[row * 3 + column] += a[row * 3 + k] * b[k * 3 + column]
                }
            }
        }
        return result
    }

    private func invert(_ m: [Double]) -> [Double]? {
        let c0 = m[4] * m[8] - m[5] * m[7]
        let c1 = m[2] * m[7] - m[1] * m[8]
        let c2 = m[1] * m[5] - m[2] * m[4]
        let det = m[0] * c0 + m[3] * c1 + m[6] * c2
        guard abs(det) > 1e-9 else { return nil }

        let c3 = m[5] * m[6] - m[3] * m[8]
        let c4 = m[0] * m[8] - m[2] * m[6]
        let c5 = m[2] * m[3] - m[0] * m[5]
        let c6 = m[3] * m[7] - m[4] * m[6]
        let c7 = m[1] * m[6] - m[0] * m[7]
        let c8 = m[0] * m[4] - m[1] * m[3]
        return [c0 / det, c1 / det, c2 / det,
                c3 / det, c4 / det, c5 / det,
                c6 / det, c7 / det, c8 / det]
    }
}
