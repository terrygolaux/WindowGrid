import AppKit

/// Monochrome version of the app icon. As a template image, macOS tints it to match the menu bar.
@MainActor
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            func tile(_ rect: NSRect) {
                NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
            }
            NSColor.black.setFill()
            tile(NSRect(x: 1, y: 1, width: 7.5, height: 14))
            tile(NSRect(x: 9.5, y: 8.5, width: 7.5, height: 6.5))
            tile(NSRect(x: 9.5, y: 1, width: 7.5, height: 6.5))

            // Cut a ring out of the tiles so the handle stays readable at this size.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSBezierPath(ovalIn: NSRect(x: 4, y: 3, width: 10, height: 10)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSBezierPath(ovalIn: NSRect(x: 5, y: 4, width: 8, height: 8)).fill()

            // Double arrow, cut out of the handle.
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 6, y: 8))
            for (x, y) in [(8.25, 10.25), (8.25, 8.75), (9.75, 8.75), (9.75, 10.25), (12, 8),
                           (9.75, 5.75), (9.75, 7.25), (8.25, 7.25), (8.25, 5.75)] {
                arrow.line(to: NSPoint(x: x, y: y))
            }
            arrow.close()
            arrow.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
