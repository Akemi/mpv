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

/// Everything we know about the display a window is on, and its mapping to a pl_color_space.
///
/// NSScreen only reports the EDR headroom (relative to the SDR white) and the color profile, it
/// knows neither the peak luminance in nits, the black level, MaxFALL nor the native primaries.
/// Those come from the profile (colorants), the DisplayAttributes and the EDID (if we can find them)
/// instead.
///
/// The luminance values are expressed in libplacebo's scale, where the EDR reference white (1.0)
/// is PL_COLOR_SDR_WHITE, like the wayland backend does it. This makes ref_luma unnecessary.
class DisplayInfo {
    let log: LogHelper
    let edid: EDID
    let attributes: DisplayAttributes
    let icc: ICCProfile

    // doesn't change with brightness or EDR state
    var primaries: pl_raw_primaries?

    // guards csp, which is also read from the vo thread
    let lock: NSLock = NSLock()
    var csp = pl_color_space()

    init(screen: NSScreen, log: LogHelper) {
        self.log = log
        edid = EDID(displayID: screen.displayID)
        attributes = DisplayAttributes(displayID: screen.displayID)
        icc = ICCProfile(colorSpace: screen.colorSpace)

        update(screen: screen)
    }

    /// Main thread only. Reads all the display data again.
    func update(screen: NSScreen) {
        edid.update(displayID: screen.displayID)
        attributes.update(displayID: screen.displayID)
        icc.update(colorSpace: screen.colorSpace)
        updatePrimaries(screen)

        let new = makeCsp(screen)

        lock.lock()
        csp = new
        lock.unlock()

        let hdr = new.transfer == PL_COLOR_TRC_PQ
        log.verbose("Display color space: \(hdr ? "HDR" : "SDR") - " +
                    "max luma: \(new.hdr.max_luma) - min luma: \(new.hdr.min_luma) - " +
                    "max fall: \(new.hdr.max_fall)")
    }

    /// Any thread.
    func preferredCsp() -> pl_color_space {
        lock.lock()
        defer { lock.unlock() }
        return csp
    }

    private func updatePrimaries(_ screen: NSScreen) {
        var source = "none"
        primaries = nil

        if let prim = icc.primaries {
            primaries = prim
            source = "ICC profile"
        } else if let prim = edid.primaries {
            primaries = prim
            source = "EDID"
        } else {
            // last resort, the widest of the two gamuts AppKit can tell us about
            let widest = screen.canRepresent(.p3) ? PL_COLOR_PRIM_DISPLAY_P3 : PL_COLOR_PRIM_BT_709
            if let raw = pl_raw_primaries_get(widest) {
                primaries = raw.pointee
                source = "canRepresent"
            }
        }

        log.verbose("Display gamut source: \(source) - " +
                    "EDID: \(edid.found ? "found" : "not found") - " +
                    "EDID HDR metadata: \(edid.hdrStatic != nil ? "available" : "unavailable") - " +
                    "DisplayAttributes: \(attributes.found ? "found" : "not found") - " +
                    "luminance: \(attributes.maxLuma > 0 ? "available" : "unavailable")")
        log.verbose("Display primaries - ICC profile: \(describe(icc.primaries)) - EDID: \(describe(edid.primaries))")
        if icc.primaries == nil {
            log.verbose("ICC profile: \(icc.report)")
        }
        if !edid.found {
            log.verbose("EDID lookup: \(edid.report)")
        }
    }

    private func describe(_ prim: pl_raw_primaries?) -> String {
        guard let p = prim else { return "none" }
        return String(format: "R %.4f %.4f, G %.4f %.4f, B %.4f %.4f, W %.4f %.4f",
                      p.red.x, p.red.y, p.green.x, p.green.y, p.blue.x, p.blue.y, p.white.x, p.white.y)
    }

    private func makeCsp(_ screen: NSScreen) -> pl_color_space {
        var result = pl_color_space()

        if let prim = primaries {
            result.hdr.prim = prim
            result.primaries = knownPrimaries(prim)
        }

        // reference is what the display can show without additional tone mapping, 0 if the display
        // doesn't support reference rendering. current is 1.0 as long as nothing on screen uses EDR,
        // potential is constant. Whether the display is HDR capable can only be told by the latter two,
        // otherwise a display would never leave SDR, because nothing uses EDR until we ask for it.
        var reference = 0.0
#if HAVE_MACOS_11_FEATURES
        if #available(macOS 11.0, *) {
            reference = Double(screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
        }
#endif
        let potential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        let current = Double(screen.maximumExtendedDynamicRangeColorComponentValue)
        log.verbose("EDR headroom - reference: \(reference) - current: \(current) - potential: \(potential)")

        guard potential > 1.0 || reference > 1.0 else {
            // SDR display, like on windows the peak isn't reported, it needs calibration and the
            // user can set it with --target-peak. No black level available either.
            result.transfer = PL_COLOR_TRC_SRGB
            return result
        }

        let headroom = reference > 1.0 ? reference : (current > 1.0 ? current : potential)
        let maxLuma = Double(PL_COLOR_SDR_WHITE) * headroom

        // The values are relative to the EDR reference white (1.0 == PL_COLOR_SDR_WHITE), which is only
        // exactly true for linear output. For PQ macOS interprets the reference white differently
        // depending on the display and mode (100 or 203 nits), see mpv issue 16899.
        result.transfer = PL_COLOR_TRC_PQ
        result.hdr.max_luma = Float(maxLuma)
        result.hdr.max_cll = result.hdr.max_luma
        // black level is unknown, macOS maps the output to the display anyway
        result.hdr.min_luma = 1e-6

        // The luminance of the display is absolute, prefer what macOS parsed over the EDID, which often has
        // no values. Scale them with the same factor that maps the peak of the display to our peak, this
        // keeps the contrast ratio and MaxFALL/peak ratio of the display intact.
        var peak = attributes.maxLuma
        var black = attributes.minLuma
        var fall = 0.0
        if peak <= 0, let meta = edid.hdrStatic {
            peak = meta.maxLuma
            black = meta.minLuma
            fall = meta.maxFall
        }
        if peak > 0 {
            let scale = maxLuma / peak
            if black > 0 {
                result.hdr.min_luma = Float(black * scale)
            }
            result.hdr.max_fall = Float(fall * scale)
        }

        return result
    }

    /// the matching pl_color_primaries, if there is one. Otherwise unknown, which
    /// leaves it to mp_get_best_prim_container
    private func knownPrimaries(_ primaries: pl_raw_primaries) -> pl_color_primaries {
        var prim = primaries
        let candidates = [PL_COLOR_PRIM_BT_709, PL_COLOR_PRIM_DISPLAY_P3, PL_COLOR_PRIM_BT_2020]
        for candidate in candidates {
            if let reference = pl_raw_primaries_get(candidate), pl_raw_primaries_similar(reference, &prim) {
                return candidate
            }
        }
        return PL_COLOR_PRIM_UNKNOWN
    }
}
