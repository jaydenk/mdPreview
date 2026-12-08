import Foundation

/// Where a new document window goes when another is already open: one step down and to the right
/// of it, at its size, so its title bar stays in sight. Plain arithmetic on frames, so it can be
/// tested without a screen.
enum WindowCascade {
    /// The step, in points, right and down. It is the step AppKit's own `cascadeTopLeft(from:)`
    /// took for this window's style (titled, unified toolbar) on macOS 27.
    static let offset: CGFloat = 29

    /// The frame for a window cascaded from `reference`, kept on `visibleFrame` (the visible frame
    /// of the reference window's screen; nil when no screen is known, and then nothing is
    /// constrained). A frame that would run off the right or bottom edge starts again at the
    /// visible frame's top-left corner, and a reference larger than the visible frame gives a frame
    /// as large as fits.
    static func frame(after reference: CGRect, in visibleFrame: CGRect?) -> CGRect {
        guard let visible = visibleFrame else {
            return reference.offsetBy(dx: offset, dy: -offset)
        }
        let width = min(reference.width, visible.width)
        let height = min(reference.height, visible.height)
        let left = max(reference.minX + offset, visible.minX)
        let top = min(reference.maxY, visible.maxY) - offset
        if left + width > visible.maxX || top - height < visible.minY {
            return CGRect(x: visible.minX, y: visible.maxY - height, width: width, height: height)
        }
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}
