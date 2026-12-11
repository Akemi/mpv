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
import IOKit

/// The EDID of a display, with the parts we are interested in already parsed.
class EDID {
    struct HdrStaticMetadata {
        var maxLuma: Double // cd/m2, desired content max luminance
        var maxFall: Double // cd/m2, 0 if undefined
        var minLuma: Double // cd/m2, 0 if undefined
    }

    var found: Bool = false
    var primaries: pl_raw_primaries?
    var hdrStatic: HdrStaticMetadata?

    // the display ids and the EDIDs seen in the registry, for debugging a failed lookup
    var report: String = ""

    // vendor, model and serial of the display the data belongs to, the EDID doesn't change as long as
    // those don't, so the (expensive) registry search is only done for a different display
    var foundKey: String?

    init(displayID: CGDirectDisplayID) {
        update(displayID: displayID)
    }

    func update(displayID: CGDirectDisplayID) {
        let key = String(format: "%08x:%08x:%08x", CGDisplayVendorNumber(displayID),
                         CGDisplayModelNumber(displayID), CGDisplaySerialNumber(displayID))
        guard key != foundKey else { return }

        found = false
        primaries = nil
        hdrStatic = nil
        foundKey = nil

        var candidates: [String] = []
        let bytes = readBytes(displayID: displayID, candidates: &candidates)
        report = "display \(key) - registry [\(candidates.joined(separator: ", "))]"

        guard let data = bytes else { return }

        found = true
        foundKey = key
        primaries = parsePrimaries(data)
        hdrStatic = parseHdrStatic(data)
    }

    /// There is no documented way to get the EDID. It is published as a property of some service in the
    /// IORegistry, "EDID" on Apple Silicon and "IODisplayEDID" on Intel, but not on a fixed class, so
    /// look at every entry. There is also no direct link to a CGDirectDisplayID, so identify the display
    /// by vendor, model and serial number. Identical monitors without serial are ambiguous.
    private func readBytes(displayID: CGDirectDisplayID, candidates: inout [String]) -> [UInt8]? {
        let mainPort: mach_port_t
        if #available(macOS 12.0, *) { mainPort = kIOMainPortDefault } else { mainPort = kIOMasterPortDefault }

        var iterator = io_iterator_t()
        let options = IOOptionBits(kIORegistryIterateRecursively)
        guard IORegistryCreateIterator(mainPort, kIOServicePlane, options, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var result: [UInt8]?
        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            for key in ["EDID", "IODisplayEDID", "IODisplayEDIDOriginal"] {
                let property = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)
                guard let data = property?.takeRetainedValue() as? Data else { continue }

                let bytes = [UInt8](data)
                guard isValid(bytes) else { continue }

                let id = ids(bytes)
                candidates.append(String(format: "%08x:%08x:%08x", id.vendor, id.product, id.serial))
                if result == nil && matches(bytes, displayID: displayID) {
                    result = bytes
                }
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return result
    }

    private func isValid(_ bytes: [UInt8]) -> Bool {
        return bytes.count >= 128 && Array(bytes[0..<8]) == [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
    }

    // the same numbers CGDisplayVendorNumber, CGDisplayModelNumber and CGDisplaySerialNumber return
    private func ids(_ bytes: [UInt8]) -> (vendor: UInt32, product: UInt32, serial: UInt32) {
        let vendor = (UInt32(bytes[8]) << 8) | UInt32(bytes[9])
        let product = UInt32(bytes[10]) | (UInt32(bytes[11]) << 8)
        let serialLo = UInt32(bytes[12]) | (UInt32(bytes[13]) << 8)
        let serialHi = (UInt32(bytes[14]) << 16) | (UInt32(bytes[15]) << 24)
        return (vendor, product, serialLo | serialHi)
    }

    private func matches(_ bytes: [UInt8], displayID: CGDirectDisplayID) -> Bool {
        let id = ids(bytes)
        let cgVendor = CGDisplayVendorNumber(displayID)
        let cgModel = CGDisplayModelNumber(displayID)
        let cgSerial = CGDisplaySerialNumber(displayID)

        let swapped = ((id.vendor & 0xFF) << 8) | (id.vendor >> 8)
        return (cgVendor == id.vendor || cgVendor == swapped) && cgModel == id.product &&
               (cgSerial == 0 || id.serial == 0 || cgSerial == id.serial)
    }

    /// native primaries and white point from the base block
    private func parsePrimaries(_ bytes: [UInt8]) -> pl_raw_primaries? {
        // 10 bit values, the 8 msb are in bytes 27-34 and the 2 lsb of each in bytes 25 and 26
        func coord(_ msb: Int, _ lsb: Int, _ shift: Int) -> Float {
            let value = (Int(bytes[msb]) << 2) | ((Int(bytes[lsb]) >> shift) & 0x3)
            return Float(value) / 1024.0
        }

        var prim = pl_raw_primaries(
            red: pl_cie_xy(x: coord(27, 25, 6), y: coord(28, 25, 4)),
            green: pl_cie_xy(x: coord(29, 25, 2), y: coord(30, 25, 0)),
            blue: pl_cie_xy(x: coord(31, 26, 6), y: coord(32, 26, 4)),
            white: pl_cie_xy(x: coord(33, 26, 2), y: coord(34, 26, 0))
        )
        return pl_primaries_valid(&prim) ? prim : nil
    }

    /// CTA-861 HDR static metadata data block
    private func parseHdrStatic(_ bytes: [UInt8]) -> HdrStaticMetadata? {
        let extensions = Int(bytes[126])
        guard extensions > 0 else { return nil }

        for block in 1...extensions {
            let base = block * 128
            // CTA extension, data blocks start at byte 4 and end where the detailed timings begin
            guard base + 128 <= bytes.count, bytes[base] == 0x02 else { continue }

            let end = min(Int(bytes[base + 2]), 127)
            var i = 4
            while i < end {
                let tag = bytes[base + i] >> 5
                let length = Int(bytes[base + i] & 0x1F)
                guard i + length < 128 else { break }

                // extended tag 7 with extension tag 6, followed by EOTFs, descriptors, max, max FALL, min
                if tag == 7 && length >= 4 && bytes[base + i + 1] == 6 {
                    let maxRaw = Double(bytes[base + i + 4])
                    let fallRaw = length >= 5 ? Double(bytes[base + i + 5]) : 0
                    let minRaw = length >= 6 ? Double(bytes[base + i + 6]) : 0
                    guard maxRaw > 0 else { return nil }

                    let maxLuma = 50.0 * pow(2.0, maxRaw / 32.0)
                    return HdrStaticMetadata(
                        maxLuma: maxLuma,
                        maxFall: fallRaw > 0 ? 50.0 * pow(2.0, fallRaw / 32.0) : 0,
                        minLuma: minRaw > 0 ? maxLuma * pow(minRaw / 255.0, 2.0) / 100.0 : 0
                    )
                }
                i += length + 1
            }
        }
        return nil
    }
}
