// Draws the app icons: a musical note with a record for its head, in eight
// colors, and a few other musical things.
// Usage: swift scripts/make-icon.swift App/OpenEncore/Assets.xcassets
import AppKit

typealias Color3 = (r: Double, g: Double, b: Double)
enum Design { case note, record, headphones, cassette, keys, levels }
struct Palette { let name: String; var design = Design.note; let back: [Color3]; let ink: [Color3] }
let palettes = [
    Palette(name: "Black", back: [(0, 0, 0), (0, 0, 0)], ink: [(1, 1, 1), (1, 1, 1), (0.80, 0.80, 0.82)]),
    Palette(name: "Dusk", back: [(0.17, 0.10, 0.36), (0.06, 0.04, 0.14)], ink: [(1, 0.80, 0.42), (1, 0.45, 0.42), (0.86, 0.36, 0.78)]),
    Palette(name: "Midnight", back: [(0.08, 0.13, 0.30), (0.02, 0.03, 0.10)], ink: [(1, 1, 1), (0.74, 0.80, 0.96), (0.46, 0.54, 0.82)]),
    Palette(name: "Daybreak", back: [(1, 0.95, 0.88), (1, 0.80, 0.68)], ink: [(1, 0.62, 0.26), (0.94, 0.36, 0.26), (0.76, 0.20, 0.36)]),
    Palette(name: "Lagoon", back: [(0.02, 0.30, 0.36), (0.01, 0.10, 0.15)], ink: [(0.90, 1, 0.82), (0.36, 0.92, 0.80), (0.16, 0.62, 0.80)]),
    Palette(name: "Forest", back: [(0.10, 0.27, 0.17), (0.03, 0.09, 0.06)], ink: [(1, 0.96, 0.62), (0.72, 0.86, 0.40), (0.30, 0.66, 0.40)]),
    Palette(name: "Blossom", back: [(1, 0.95, 0.97), (1, 0.76, 0.86)], ink: [(1, 0.52, 0.62), (0.90, 0.28, 0.52), (0.62, 0.20, 0.56)]),
    Palette(name: "Mono", back: [(0.17, 0.17, 0.17), (0.05, 0.05, 0.05)], ink: [(1, 1, 1), (0.92, 0.92, 0.92), (0.72, 0.72, 0.72)]),
    Palette(name: "Vinyl", design: .record, back: [(0.98, 0.72, 0.36), (0.88, 0.36, 0.24)], ink: [(0.16, 0.12, 0.14), (0.10, 0.07, 0.09), (0.05, 0.03, 0.05)]),
    Palette(name: "Headphones", design: .headphones, back: [(0.30, 0.42, 0.98), (0.42, 0.16, 0.72)], ink: [(1, 1, 1), (0.92, 0.94, 1), (0.80, 0.84, 1)]),
    Palette(name: "Cassette", design: .cassette, back: [(0.10, 0.42, 0.46), (0.04, 0.18, 0.26)], ink: [(1, 0.90, 0.70), (0.99, 0.72, 0.44), (0.95, 0.48, 0.36)]),
    Palette(name: "Keys", design: .keys, back: [(0.20, 0.20, 0.24), (0.06, 0.06, 0.08)], ink: [(1, 1, 1), (0.96, 0.95, 0.94), (0.86, 0.85, 0.86)]),
    Palette(name: "Levels", design: .levels, back: [(0.09, 0.09, 0.13), (0.02, 0.02, 0.04)], ink: [(0.98, 0.42, 0.62), (0.98, 0.72, 0.36), (0.42, 0.92, 0.66)]),
]
/// Collects outlines into one, so overlaps don't cancel out.
final class Shape {
    var path: CGPath = CGMutablePath()
    func addPath(_ other: CGPath) { path = path.isEmpty ? other.normalized() : path.union(other.normalized()) }
}
func color(_ c: Color3, _ a: Double = 1) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: a) }
func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: stops)! }

func draw(_ p: Palette, side: Int) -> Data {
    let size = 1024.0
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.scaleBy(x: Double(side) / size, y: Double(side) / size)
    let outside: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    context.drawLinearGradient(gradient(p.back.map { color($0) }, [0, 1]), start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: outside)

    // Shapes in the ink color, then details cut back out in the background's.
    let mark = Shape(), cut = Shape()
    func stroke(_ path: CGPath, _ width: Double, into target: Shape, cap: CGLineCap = .round) { target.addPath(path.copy(strokingWithWidth: width, lineCap: cap, lineJoin: .round, miterLimit: 1)) }
    func circle(_ x: Double, _ y: Double, _ r: Double) -> CGPath { CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil) }
    func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> CGPath { CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil) }
    func arc(_ x: Double, _ y: Double, _ r: Double, _ from: Double, _ to: Double) -> CGPath {
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: x, y: y), radius: r, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: false)
        return path
    }
    /// Two glints that make a disc read as a record.
    func grooves(_ x: Double, _ y: Double, _ radii: [Double], _ width: Double) {
        for r in radii { for a in [20.0, 200] { stroke(arc(x, y, r, a, a + 70), width, into: cut) } }
    }

    switch p.design {
    case .note:
        let (x, y, r) = (420.0, 352.0, 196.0)
        mark.addPath(circle(x, y, r))
        mark.addPath(box(x + r - 66, y, 66, 494, 33))
        mark.addPath(box(x + r - 66, y, 66, 60, 0))
        let flag = CGMutablePath(), left = x + r - 66
        flag.move(to: CGPoint(x: left + 33, y: 806))
        flag.addCurve(to: CGPoint(x: 800, y: 474), control1: CGPoint(x: left + 74, y: 716), control2: CGPoint(x: 846, y: 676))
        flag.addCurve(to: CGPoint(x: left + 20, y: 640), control1: CGPoint(x: 770, y: 584), control2: CGPoint(x: 690, y: 622))
        flag.closeSubpath()
        mark.addPath(flag)
        stroke(flag, 26, into: mark)
        grooves(x, y, [140, 104], 15)
        cut.addPath(circle(x, y, 42))
    case .record:
        mark.addPath(circle(512, 512, 352))
        grooves(512, 512, [300, 256, 212], 14)
        cut.addPath(circle(512, 512, 136))
    case .headphones:
        stroke(arc(512, 470, 286, 0, 180), 76, into: mark, cap: .butt)
        mark.addPath(box(160, 230, 172, 290, 76))
        mark.addPath(box(692, 230, 172, 290, 76))
        for (i, h) in [70.0, 150, 230, 130, 80].enumerated() { mark.addPath(box(395 + Double(i) * 49, 400 - h / 2, 34, h, 17)) }
    case .cassette:
        mark.addPath(box(152, 268, 720, 488, 70))
        cut.addPath(box(220, 420, 584, 226, 113))
        let foot = CGMutablePath()
        foot.addLines(between: [CGPoint(x: 330, y: 268), CGPoint(x: 366, y: 350), CGPoint(x: 658, y: 350), CGPoint(x: 694, y: 268)])
        stroke(foot, 20, into: cut)
    case .keys:
        for i in 0..<4 { mark.addPath(box(166 + Double(i) * 176, 214, 164, 596, 34)) }
        for i in [0.0, 1, 2] { cut.addPath(box(166 + 170 + i * 176 - 56, 446, 112, 380, 24)) }
    case .levels:
        for (i, h) in [250.0, 470, 640, 380, 540, 220].enumerated() { mark.addPath(box(178 + Double(i) * 116, 512 - h / 2, 88, h, 44)) }
    }
    /// Fills a shape with a diagonal gradient. Clipping to an empty shape would fill everything.
    func fill(_ shape: CGPath, _ colors: [Color3], from: CGPoint, to: CGPoint) {
        guard !shape.isEmpty else { return }
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.drawLinearGradient(gradient(colors.map { color($0) }, colors.count == 2 ? [0, 1] : [0, 0.5, 1]), start: from, end: to, options: outside)
        context.restoreGState()
    }
    func ink(_ shape: CGPath) { fill(shape, p.ink, from: CGPoint(x: 230, y: 800), to: CGPoint(x: 790, y: 230)) }
    ink(mark.path)
    fill(cut.path, p.back, from: CGPoint(x: 0, y: size), to: CGPoint(x: size, y: 0))
    // What sits inside a cut: a record's spindle, a cassette's reels.
    let top = Shape()
    if p.design == .record { top.addPath(circle(512, 512, 30)) }
    if p.design == .cassette {
        for x in [333.0, 691] { stroke(circle(x, 533, 55), 42, into: top) }
        top.addPath(box(452, 494, 120, 78, 18))
    }
    ink(top.path)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let assets = URL(fileURLWithPath: CommandLine.arguments[1]), info = #""info":{"author":"xcode","version":1}"#
func write(_ folder: String, _ png: Data, _ entry: String) throws {
    let folder = assets.appendingPathComponent(folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try png.write(to: folder.appendingPathComponent("icon.png"))
    try Data(#"{"images":[{"filename":"icon.png",\#(entry)}],\#(info)}"#.utf8).write(to: folder.appendingPathComponent("Contents.json"))
}
for p in palettes {
    try write(p.name == palettes[0].name ? "AppIcon.appiconset" : "AppIcon-\(p.name).appiconset", draw(p, side: 1024), #""idiom":"universal","platform":"ios","size":"1024x1024""#)
    // Apps can't show their own icons, so the picker has small copies.
    try write("Icon-\(p.name).imageset", draw(p, side: 216), #""idiom":"universal","scale":"3x""#)
}
