import AppKit

/// docs/ui.md §2: a monochrome cow glyph whose opacity carries the state, plus a coloured dot
/// only when something needs the user.
enum MenuBarIcon {
    /// The bare glyph as a template, for use inside the popover.
    static var glyph: NSImage {
        image(for: .connected)
    }

    static func image(for phase: WarpState.Phase) -> NSImage {
        let (opacity, dot): (CGFloat, NSColor?) =
            switch phase {
            case .connected: (1, nil)
            // shortcut: static half opacity; docs/ui.md also allows a pulse when Reduce Motion is off.
            case .connecting: (0.5, nil)
            case .disconnected: (0.38, nil)
            case .daemonDown: (0.38, .systemRed)
            case .reauthRequired: (0.65, .systemOrange)
            case .paused: (0.55, .systemBlue)
            }
        let slashed = phase == .daemonDown

        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // A template image is tinted by the menu bar; a dotted one keeps its colours and tints itself.
            let ink = dot == nil ? NSColor.black : NSColor.labelColor
            // One layer, so overlapping parts of the glyph do not add up to a darker patch when dimmed.
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            ink.setFill()
            cow().forEach { $0.fill() }
            context.endTransparencyLayer()
            context.setAlpha(1)
            if slashed {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 2.5, y: 15.5))
                slash.line(to: NSPoint(x: 15.5, y: 2.5))
                slash.lineCapStyle = .round
                // Cut a gap around the slash so it reads against the glyph.
                context.setBlendMode(.clear)
                slash.lineWidth = 3.4
                slash.stroke()
                context.setBlendMode(.normal)
                ink.setStroke()
                slash.lineWidth = 1.4
                slash.stroke()
            }
            if let dot {
                context.setBlendMode(.clear)
                NSBezierPath(ovalIn: NSRect(x: 11.5, y: 11.5, width: 6.5, height: 6.5)).fill()
                context.setBlendMode(.normal)
                dot.setFill()
                NSBezierPath(ovalIn: NSRect(x: 12.5, y: 12.5, width: 4.5, height: 4.5)).fill()
            }
            return true
        }
        // shortcut: with a dot the glyph uses labelColor, which follows the app's appearance, not the
        // menu bar's; on a light app under a dark menu bar it can look too dark. Draw into the status
        // item's own appearance if that shows up.
        image.isTemplate = dot == nil
        return image
    }

    /// Placeholder art: a cow head (horns, ears, eyes, muzzle) in an 18 pt box with y pointing down.
    /// Drawn for the left half and mirrored.
    private static func cow() -> [NSBezierPath] {
        func point(_ x: CGFloat, _ y: CGFloat, mirrored: Bool) -> NSPoint {
            NSPoint(x: mirrored ? 18 - x : x, y: y)
        }

        let head = NSBezierPath()
        // Even-odd: the eyes and the muzzle are holes, the nostrils inside the muzzle are solid again.
        head.windingRule = .evenOdd
        head.move(to: NSPoint(x: 6.0, y: 4.6))
        head.line(to: NSPoint(x: 12.0, y: 4.6))
        head.curve(to: NSPoint(x: 13.2, y: 8.5), controlPoint1: NSPoint(x: 13.2, y: 4.6), controlPoint2: NSPoint(x: 13.4, y: 6.5))
        head.curve(to: NSPoint(x: 14.4, y: 13.0), controlPoint1: NSPoint(x: 14.4, y: 9.6), controlPoint2: NSPoint(x: 14.8, y: 11.4))
        head.curve(to: NSPoint(x: 9.0, y: 16.4), controlPoint1: NSPoint(x: 13.9, y: 15.2), controlPoint2: NSPoint(x: 11.6, y: 16.4))
        head.curve(to: NSPoint(x: 3.6, y: 13.0), controlPoint1: NSPoint(x: 6.4, y: 16.4), controlPoint2: NSPoint(x: 4.1, y: 15.2))
        head.curve(to: NSPoint(x: 4.8, y: 8.5), controlPoint1: NSPoint(x: 3.2, y: 11.4), controlPoint2: NSPoint(x: 3.6, y: 9.6))
        head.curve(to: NSPoint(x: 6.0, y: 4.6), controlPoint1: NSPoint(x: 4.6, y: 6.5), controlPoint2: NSPoint(x: 4.8, y: 4.6))
        head.close()
        head.appendOval(in: NSRect(x: 5.2, y: 10.6, width: 7.6, height: 4.6))
        head.appendOval(in: NSRect(x: 6.6, y: 12.2, width: 1.5, height: 1.5))
        head.appendOval(in: NSRect(x: 9.9, y: 12.2, width: 1.5, height: 1.5))
        head.appendOval(in: NSRect(x: 6.05, y: 7.15, width: 1.7, height: 1.7))
        head.appendOval(in: NSRect(x: 10.25, y: 7.15, width: 1.7, height: 1.7))

        return [head] + [false, true].flatMap { mirrored -> [NSBezierPath] in
            let horn = NSBezierPath()
            horn.move(to: point(5.6, 5.2, mirrored: mirrored))
            horn.curve(
                to: point(3.4, 1.4, mirrored: mirrored),
                controlPoint1: point(3.2, 5.0, mirrored: mirrored), controlPoint2: point(2.8, 3.0, mirrored: mirrored)
            )
            horn.curve(
                to: point(7.4, 4.2, mirrored: mirrored),
                controlPoint1: point(3.8, 3.0, mirrored: mirrored), controlPoint2: point(4.8, 3.8, mirrored: mirrored)
            )
            horn.close()

            let ear = NSBezierPath()
            ear.move(to: point(4.9, 6.9, mirrored: mirrored))
            ear.curve(
                to: point(0.8, 8.2, mirrored: mirrored),
                controlPoint1: point(3.4, 6.4, mirrored: mirrored), controlPoint2: point(1.8, 6.9, mirrored: mirrored)
            )
            ear.curve(
                to: point(4.8, 9.2, mirrored: mirrored),
                controlPoint1: point(2.2, 9.3, mirrored: mirrored), controlPoint2: point(3.6, 9.5, mirrored: mirrored)
            )
            ear.close()
            return [horn, ear]
        }
    }
}
