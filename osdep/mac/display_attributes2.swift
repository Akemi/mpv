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

/// The DisplayAttributes macOS publishes in the IORegistry for a display. They are parsed from the
/// EDID and the extension blocks (including the Dolby Vision one), so they can contain more than the
/// HDR static metadata block, which many displays leave without luminance values.
class DisplayAttributes {
    var found: Bool = false
    var maxLuma: Double = 0 // cd/m2, 0 if unknown
    var minLuma: Double = 0 // cd/m2, 0 if unknown

    // vendor, model and serial of the display the data belongs to, the attributes don't change as long
    // as those don't, so the (expensive) registry search is only done for a different display
    var foundKey: String?

    init(displayID: CGDirectDisplayID) {
        update(displayID: displayID)
    }

    func update(displayID: CGDirectDisplayID) {
        let key = String(format: "%08x:%08x:%08x", CGDisplayVendorNumber(displayID),
                         CGDisplayModelNumber(displayID), CGDisplaySerialNumber(displayID))
        guard key != foundKey else { return }

        found = false
        maxLuma = 0
        minLuma = 0
        foundKey = nil

        guard let attributes = readAttributes(displayID: displayID) else { return }

        found = true
        foundKey = key
        if let luminance = attributes["Luminance"] as? [String: Any] {
            maxLuma = fixedPoint(luminance["Max"])
            minLuma = fixedPoint(luminance["Min"])
        }
    }

    /// The attributes are a property of some service in the IORegistry, but not on a fixed class, so
    /// look at every entry. They contain the vendor, model and serial number to identify the display.
    private func readAttributes(displayID: CGDirectDisplayID) -> [String: Any]? {
        let mainPort: mach_port_t
        if #available(macOS 12.0, *) { mainPort = kIOMainPortDefault } else { mainPort = kIOMasterPortDefault }

        var iterator = io_iterator_t()
        let options = IOOptionBits(kIORegistryIterateRecursively)
        guard IORegistryCreateIterator(mainPort, kIOServicePlane, options, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var result: [String: Any]?
        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            let property = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString,
                                                           kCFAllocatorDefault, 0)
            let value = property?.takeRetainedValue()
            IOObjectRelease(entry)

            if let attributes = value as? [String: Any], matches(attributes, displayID: displayID) {
                result = attributes
                break
            }
            entry = IOIteratorNext(iterator)
        }
        return result
    }

    private func matches(_ attributes: [String: Any], displayID: CGDirectDisplayID) -> Bool {
        guard let product = attributes["ProductAttributes"] as? [String: Any],
              let vendor = (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value,
              let model = (product["ProductID"] as? NSNumber)?.uint32Value else { return false }

        let serial = (product["SerialNumber"] as? NSNumber)?.uint32Value ?? 0
        let cgSerial = CGDisplaySerialNumber(displayID)

        return vendor == CGDisplayVendorNumber(displayID) && model == CGDisplayModelNumber(displayID) &&
               (cgSerial == 0 || serial == 0 || cgSerial == serial)
    }

    /// 16.16 fixed point
    private func fixedPoint(_ value: Any?) -> Double {
        return ((value as? NSNumber)?.doubleValue ?? 0) / 65536.0
    }
}
