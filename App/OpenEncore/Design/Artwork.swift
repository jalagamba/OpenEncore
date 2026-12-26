import ImageIO
import SwiftUI
import UIKit

/// Colors taken from a cover, adjusted so white text stays readable on them.
struct Palette: Equatable {
    /// Light enough for dark backgrounds.
    var accent: RGB
    var top: RGB
    var bottom: RGB

    static let dusk = Palette(accent: RGB(1, 0.56, 0.40), top: RGB(0.24, 0.15, 0.30), bottom: RGB(0.05, 0.04, 0.09))

    init(accent: RGB, top: RGB, bottom: RGB) { (self.accent, self.top, self.bottom) = (accent, top, bottom) }

    init(hue: Double, saturation: Double) {
        // Yellows and greens look brighter than blues, so they get less.
        let glare = max(0, 1 - abs(hue - 0.22) / 0.2)
        accent = RGB(hue: hue, saturation: min(saturation, 0.62), brightness: 1)
        top = RGB(hue: hue, saturation: min(saturation * 0.9, 0.75), brightness: 0.42 - glare * 0.1)
        bottom = RGB(hue: hue, saturation: min(saturation, 0.6), brightness: 0.09)
    }

    /// The palette of a chosen color rather than a cover.
    init(tint: RGB) {
        let c = tint.hsb
        self.init(hue: c.h, saturation: c.s)
    }

    /// The background of a page about this cover, top and bottom.
    func page(_ scheme: ColorScheme) -> [RGB] { scheme == .dark ? [top, bottom] : [accent.mix(.white, 0.62), accent.mix(.white, 0.9)] }

    /// Finds the strongest vivid hue in a small copy of the image.
    init?(_ image: CGImage) {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var weight = [Double](repeating: 0, count: 24), hues = weight, saturations = weight
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
            let (high, low) = (max(r, g, b), min(r, g, b))
            guard high > 0.12, high > low else { continue }
            let s = (high - low) / high
            var h = high == r ? (g - b) / (high - low) : high == g ? 2 + (b - r) / (high - low) : 4 + (r - g) / (high - low)
            h = (h / 6 + 1).truncatingRemainder(dividingBy: 1)
            let bin = min(Int(h * 24), 23), w = s * s * high
            weight[bin] += w
            hues[bin] += h * w
            saturations[bin] += s * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 1.5 else {
            // Black-and-white covers get a quiet slate.
            self.init(accent: RGB(0.92, 0.92, 0.92), top: RGB(0.24, 0.24, 0.24), bottom: RGB(0.05, 0.05, 0.05))
            return
        }
        self.init(hue: hues[best] / weight[best], saturation: saturations[best] / weight[best])
    }
}

/// Loads and shrinks covers, and remembers their colors.
@MainActor
final class ArtworkStore {
    private let images = NSCache<NSString, UIImage>()
    private var palettes: [URL: Palette] = [:]
    private var loading: [String: Task<UIImage?, Never>] = [:]

    init() { images.totalCostLimit = 80_000_000 }

    private func key(_ url: URL, _ size: Int) -> String { "\(size)|\(url.absoluteString)" }

    func cached(_ url: URL?, size: Int) -> UIImage? { url.flatMap { images.object(forKey: key($0, size) as NSString) } }

    func image(_ url: URL?, size: Int) async -> UIImage? {
        guard let url else { return nil }
        if let hit = cached(url, size: size) { return hit }
        let key = key(url, size)
        if let running = loading[key] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: size]
            return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }.map { UIImage(cgImage: $0) }
        }
        loading[key] = task
        let image = await task.value
        loading[key] = nil
        if let image { images.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    func palette(_ url: URL?) async -> Palette? {
        guard let url else { return nil }
        if let known = palettes[url] { return known }
        guard let image = await image(url, size: 200)?.cgImage, let palette = Palette(image) else { return nil }
        palettes[url] = palette
        return palette
    }
}
