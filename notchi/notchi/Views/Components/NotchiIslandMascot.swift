import AppKit
import SwiftUI

struct NotchiIslandMascot: View {
    let mascot: NotchiIslandSnapshot.Mascot
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let image = Self.frameImage(for: mascot) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .scaleEffect(x: mascot.mirrored == true ? -1 : 1, y: 1)
                    .id(mascot)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: mascot)
        .accessibilityHidden(true)
    }

    static func frameImage(for mascot: NotchiIslandSnapshot.Mascot) -> CGImage? {
        guard let sheet = NSImage(named: mascot.sheet)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              sheet.height > 0, sheet.width >= sheet.height else { return nil }
        let side = sheet.height
        let frame = min(max(0, mascot.frame), sheet.width / side - 1)
        return sheet.cropping(to: CGRect(x: frame * side, y: 0, width: side, height: side))
    }
}
