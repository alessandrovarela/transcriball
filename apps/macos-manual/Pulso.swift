import AppKit
import SwiftUI

enum Pulso {
    static func tint(_ appearance: ColorScheme) -> Color {
        appearance == .dark ? Color(red: 84/255, green: 239/255, blue: 210/255)
                            : Color(red: 0, green: 125/255, blue: 115/255)
    }

    // The idle menu item uses a template so macOS can adapt it to any wallpaper.
    static let symbol: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let path = NSBezierPath()
            path.lineWidth = 2.5
            path.lineCapStyle = .round
            func bar(_ x: CGFloat, _ top: CGFloat, _ bottom: CGFloat) {
                path.move(to: NSPoint(x: x, y: top))
                path.line(to: NSPoint(x: x, y: bottom))
            }
            path.move(to: NSPoint(x: 5, y: 15))
            path.line(to: NSPoint(x: 15, y: 15))
            bar(10, 15, 3)
            bar(6, 10, 6); bar(14, 10, 6)
            bar(2, 10, 9); bar(18, 10, 9)
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

struct PulsoWordmark: View {
    @Environment(\.colorScheme) private var appearance
    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: Pulso.symbol).renderingMode(.template)
                .resizable().frame(width: 25, height: 22.5)
                .foregroundStyle(Pulso.tint(appearance)).accessibilityHidden(true)
            Text(verbatim: "Transcriball").font(.custom("HelveticaNeue-Bold", size: 21))
                .tracking(-1).lineLimit(1)
                .foregroundStyle(appearance == .dark ? Color(red: 165/255, green: 1, blue: 232/255)
                                                    : Color(red: 6/255, green: 62/255, blue: 67/255))
        }
    }
}
