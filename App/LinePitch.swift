import AppKit

/// Gives every line of a text view the same height: a multiple of the font size that need not be a
/// whole number of points (the design uses 1.7 for code and 1.6 for output). Each line is made a
/// whole number of points tall, so text stays sharp, and the heights alternate so the average is exact.
final class LinePitch: NSObject, NSLayoutManagerDelegate {
    var pitch: CGFloat
    var font: NSFont

    init(pitch: CGFloat, font: NSFont) {
        self.pitch = pitch
        self.font = font
    }

    /// The paragraph line height to use beside this: it covers the empty line after a final line break.
    var wholeLine: CGFloat { pitch.rounded(.down) }

    func layoutManager(
        _ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard pitch > 0 else { return false }
        let index = (lineFragmentRect.pointee.minY / pitch).rounded()
        let height = ((index + 1) * pitch).rounded() - (index * pitch).rounded()
        lineFragmentRect.pointee.size.height = height
        lineFragmentUsedRect.pointee.size.height = height
        // The text sits in the middle of its line. Its baseline is worked out from where the line
        // would start if heights were not whole numbers, then put on a whole point (a browser
        // lands a fraction higher than the plain sum, hence the 0.3).
        let content = font.ascender - font.descender
        let baseline = (index * pitch + (pitch - content) / 2 + font.ascender - 0.3).rounded(.down)
        baselineOffset.pointee = baseline - (index * pitch).rounded()
        return true
    }
}
