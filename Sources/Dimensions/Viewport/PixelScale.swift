// The number of pixels to a point on the screen a view is on.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import MetalKit

extension MTKView {
    /// Pixels per point of the display the view is on (2 until it is in a window).
    var screenScale: Float {
        #if os(macOS)
        Float(window?.backingScaleFactor ?? 2)
        #else
        Float(window?.screen.scale ?? traitCollection.displayScale)
        #endif
    }

    /// Pixels per point the view draws at: the display's, or fewer while the Render view draws a moving picture smaller (see
    /// `MotionResolution`). Line widths and picks go by this, so they stay right in a picture of either size.
    var pixelScale: Float {
        bounds.width > 0 && drawableSize.width > 0 ? Float(drawableSize.width / bounds.width) : screenScale
    }
}
