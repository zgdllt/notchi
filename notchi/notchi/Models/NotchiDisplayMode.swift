import Foundation

enum NotchiDisplayMode: String, CaseIterable {
    case automatic
    case classicNotch
    case nativeIsland

    enum Resolved: String {
        case classicNotch
        case nativeIsland
    }

    var title: LocalizedStringResource {
        switch self {
        case .automatic: "Automatic"
        case .classicNotch: "Classic Notch"
        case .nativeIsland: "Native Island"
        }
    }

    func resolved(nativeAvailable: Bool, hasIslandDisplay: Bool) -> Resolved {
        guard nativeAvailable else { return .classicNotch }
        switch self {
        case .automatic: return hasIslandDisplay ? .nativeIsland : .classicNotch
        case .classicNotch: return .classicNotch
        case .nativeIsland: return .nativeIsland
        }
    }

    static func hasIslandDisplay(model: String?, builtInDisplayIsOnline: Bool) -> Bool {
        guard builtInDisplayIsOnline else { return false }
        // ActivityKit authorization also covers menu bar Live Activities on other Macs.
        // The 14- and 16-inch PROLED XDR MacBook Pros: support.apple.com/108052.
        switch model {
        case "Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13": return true
        default: return false
        }
    }
}
