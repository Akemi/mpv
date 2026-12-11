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

#pragma once

#import <Cocoa/Cocoa.h>
#import <CoreVideo/CoreVideo.h>

/*
 * Thin wrappers around deprecated Cocoa/CoreVideo API that mpv still uses.
 *
 * Swift has no way to silence a deprecation warning at a single call site
 * (the only global switch, -suppress-warnings, hides every warning), so the
 * deprecated calls are made here, where clang's diagnostic pragmas work.
 * This is exposed to Swift through the bridging header (app_bridge_objc.h).
 *
 * Wrappers are named legacy_<original name>. Once Apple removes one of these
 * APIs the build will fail in this file, which is the place to drop it.
 *
 * Deprecated OpenGL API is not handled here, it is silenced with
 * GL_SILENCE_DEPRECATION (see osdep/mac/meson.build and compat.h).
 */

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

NS_ASSUME_NONNULL_BEGIN

// NSView, deprecated in macOS 10.14
static inline void legacy_NSViewSetWantsBestResolutionOpenGLSurface(NSView *view, BOOL wants)
{
    view.wantsBestResolutionOpenGLSurface = wants;
}

static inline void legacy_NSViewSetWantsExtendedDynamicRangeOpenGLSurface(NSView *view, BOOL wants)
{
    view.wantsExtendedDynamicRangeOpenGLSurface = wants;
}

// NSGraphics, deprecated in macOS 10.11
static inline void legacy_NSDisableScreenUpdates(void)
{
    NSDisableScreenUpdates();
}

static inline void legacy_NSEnableScreenUpdates(void)
{
    NSEnableScreenUpdates();
}

// NSVisualEffectMaterial, deprecated in macOS 10.14
static const NSVisualEffectMaterial LEGACY_MAT_LIGHT        = NSVisualEffectMaterialLight;
static const NSVisualEffectMaterial LEGACY_MAT_DARK         = NSVisualEffectMaterialDark;
static const NSVisualEffectMaterial LEGACY_MAT_MEDIUM_LIGHT = NSVisualEffectMaterialMediumLight;
static const NSVisualEffectMaterial LEGACY_MAT_ULTRA_DARK   = NSVisualEffectMaterialUltraDark;

// CVDisplayLink, deprecated in macOS 15.0

// The original is declared in a CF audited region and returns a retained
// object through its out parameter. Declare the same here, otherwise Swift
// imports the out parameter as Unmanaged<CVDisplayLink>? instead of CVDisplayLink?.
CF_IMPLICIT_BRIDGING_ENABLED
static inline CVReturn legacy_CVDisplayLinkCreateWithActiveCGDisplays(
    CVDisplayLinkRef _Nullable * _Nonnull CF_RETURNS_RETAINED displayLinkOut)
{
    return CVDisplayLinkCreateWithActiveCGDisplays(displayLinkOut);
}
CF_IMPLICIT_BRIDGING_DISABLED

static inline CVReturn legacy_CVDisplayLinkSetCurrentCGDisplay(CVDisplayLinkRef displayLink,
                                                               CGDirectDisplayID displayID)
{
    return CVDisplayLinkSetCurrentCGDisplay(displayLink, displayID);
}

static inline CVReturn legacy_CVDisplayLinkSetOutputHandler(CVDisplayLinkRef displayLink,
                                                            CVDisplayLinkOutputHandler handler)
{
    return CVDisplayLinkSetOutputHandler(displayLink, handler);
}

static inline CVReturn legacy_CVDisplayLinkStart(CVDisplayLinkRef displayLink)
{
    return CVDisplayLinkStart(displayLink);
}

static inline CVReturn legacy_CVDisplayLinkStop(CVDisplayLinkRef displayLink)
{
    return CVDisplayLinkStop(displayLink);
}

static inline Boolean legacy_CVDisplayLinkIsRunning(CVDisplayLinkRef displayLink)
{
    return CVDisplayLinkIsRunning(displayLink);
}

static inline CVTime legacy_CVDisplayLinkGetNominalOutputVideoRefreshPeriod(CVDisplayLinkRef displayLink)
{
    return CVDisplayLinkGetNominalOutputVideoRefreshPeriod(displayLink);
}

static inline double legacy_CVDisplayLinkGetActualOutputVideoRefreshPeriod(CVDisplayLinkRef displayLink)
{
    return CVDisplayLinkGetActualOutputVideoRefreshPeriod(displayLink);
}

NS_ASSUME_NONNULL_END

#pragma clang diagnostic pop
