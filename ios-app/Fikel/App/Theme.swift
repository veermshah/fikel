import SwiftUI

enum Theme {
    static let accent = Color(red: 1.0, green: 0.36, blue: 0.48)
    static let accent2 = Color(red: 0.55, green: 0.36, blue: 1.0)
    static let background = Color(red: 0.05, green: 0.05, blue: 0.08)
    static let card = Color.white.opacity(0.06)
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Deterministic two-tone gradient per mix/playlist so cards stay recognizable without artwork.
    static func gradient(for key: String) -> LinearGradient {
        let palette: [Color] = [
            Color(red: 1.0, green: 0.36, blue: 0.48), Color(red: 0.55, green: 0.36, blue: 1.0),
            Color(red: 0.13, green: 0.73, blue: 0.86), Color(red: 1.0, green: 0.62, blue: 0.2),
            Color(red: 0.2, green: 0.83, blue: 0.5), Color(red: 0.93, green: 0.3, blue: 0.85),
        ]
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let first = palette[hash % palette.count]
        let second = palette[(hash / palette.count + 1) % palette.count]
        return LinearGradient(colors: [first, second], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension TimeInterval {
    var mmss: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let total = Int(self)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
