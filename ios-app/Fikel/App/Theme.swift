import CoreImage
import SwiftUI

enum Theme {
    static let accent = Color(red: 1.0, green: 0.36, blue: 0.48)
    static let accent2 = Color(red: 0.55, green: 0.36, blue: 1.0)
    static let background = Color.black
    static let card = Color(white: 0.12)
    static let chip = Color(white: 0.16)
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

/// Dominant artwork color for Spotify-style gradients, cached per URL.
@MainActor
enum ArtworkTint {
    private static var cache: [URL: Color] = [:]
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func color(for url: URL?) async -> Color? {
        guard let url else { return nil }
        if let hit = cache[url] { return hit }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: image.extent)]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        let color = Color(hue: hue, saturation: min(saturation * 1.4, 0.85), brightness: min(max(brightness, 0.35), 0.55))
        cache[url] = color
        return color
    }
}

extension TimeInterval {
    var mmss: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let total = Int(self)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
