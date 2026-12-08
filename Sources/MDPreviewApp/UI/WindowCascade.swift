import Foundation

/// Where a new document window goes when another is already open: one step down and to the right
/// of it, at its size, so its title bar stays in sight.
///
/// The step comes from AppKit (`DocumentWindowController.cascadeStep(of:)`); the placement is our
/// own so that it keeps the new window on the reference window's own screen, starting again at that
/// screen's top-left corner when it would run off, and so that it is plain arithmetic on frames,
/// tested without a screen.
enum WindowCascade {
    /// The frame for a window cascaded `step` points from `reference`, kept on `visibleFrame` (the
    /// visible frame of the reference window's screen; nil when no screen is known, and then nothing
    /// is constrained). A frame that would run off the right or bottom edge starts again at the
    /// visible frame's top-left corner, and a reference larger than the visible frame gives a frame
    /// as large as fits. A rectangle with a negative size is read in its standardised form.
    static func frame(after reference: CGRect, in visibleFrame: CGRect?, step: CGFloat) -> CGRect {
        let reference = reference.standardized
        guard let visible = visibleFrame?.standardized else {
            return reference.offsetBy(dx: step, dy: -step)
        }
        let width = min(reference.width, visible.width)
        let height = min(reference.height, visible.height)
        let left = max(reference.minX + step, visible.minX)
        let top = min(reference.maxY, visible.maxY) - step
        if left + width > visible.maxX || top - height < visible.minY {
            return CGRect(x: visible.minX, y: visible.maxY - height, width: width, height: height)
        }
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}
