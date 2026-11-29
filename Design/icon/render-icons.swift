// Renders the Padphone app icon candidates and a contact sheet with CoreGraphics.
// Usage: swift render-icons.swift [outputDir] [checkDir]
//   outputDir: where candidate-*.png and contact-sheet.png go (default: current directory)
//   checkDir:  optional; writes a pixel-zoomed small-size preview there for review
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let S: CGFloat = 1024
let args = CommandLine.arguments
let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath, isDirectory: true)
let checkDir: URL? = args.count > 2 ? URL(fileURLWithPath: args[2], isDirectory: true) : nil
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

// MARK: - Primitives

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: srgb, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
}

/// Flipped by default (top-left origin, y down), so the drawing code reads like the screen.
func makeContext(width: Int, height: Int, opaque: Bool, flipped: Bool = true) -> CGContext {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: srgb, bitmapInfo: info.rawValue
    )!
    if flipped {
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
    }
    ctx.interpolationQuality = .high
    return ctx
}

func savePNG(_ image: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("Could not write \(url.path)") }
}

func circle(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r), transform: nil)
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Superellipse approximation of the iOS app icon mask.
func squircle(_ rect: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let steps = 1440
    for i in 0..<steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = rect.midX + rect.width / 2 * copysign(pow(abs(c), 2 / n), c)
        let y = rect.midY + rect.height / 2 * copysign(pow(abs(s), 2 / n), s)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

/// The four face buttons, top / right / bottom / left of `center`.
func diamond(_ center: CGPoint, _ offset: CGFloat) -> [CGPoint] {
    [
        CGPoint(x: center.x, y: center.y - offset), CGPoint(x: center.x + offset, y: center.y),
        CGPoint(x: center.x, y: center.y + offset), CGPoint(x: center.x - offset, y: center.y),
    ]
}

func union(_ paths: [CGPath]) -> CGPath {
    let p = CGMutablePath()
    paths.forEach { p.addPath($0) }
    return p
}

/// A thick arc as a fillable shape (round caps), so it can take gradients and shadows.
func arcBand(center: CGPoint, radius: CGFloat, width: CGFloat, from a0: CGFloat, to a1: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.addArc(center: center, radius: radius, startAngle: a0, endAngle: a1, clockwise: false)
    return p.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

// MARK: - Shading

func fill(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient, from: CGPoint, to: CGPoint) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(g, start: from, end: to, options: extend)
    ctx.restoreGState()
}

/// Vertical gradient over the path's own bounds.
func fillVertical(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient) {
    let b = path.boundingBoxOfPath
    fill(ctx, path, g, from: CGPoint(x: b.midX, y: b.minY), to: CGPoint(x: b.midX, y: b.maxY))
}

/// Shadow only (the shape itself is drawn far off-canvas), so translucent shapes stay clean.
/// Shadow offsets live in device space (y up), hence the negated dy.
func castShadow(_ ctx: CGContext, _ path: CGPath, blur: CGFloat, dy: CGFloat, alpha: CGFloat) {
    let far: CGFloat = 8 * S
    var shift = CGAffineTransform(translationX: far, y: 0)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: -far, height: -dy), blur: blur, color: color(0x05070D, alpha))
    ctx.addPath(path.copy(using: &shift)!)
    ctx.setFillColor(color(0x000000))
    ctx.fillPath()
    ctx.restoreGState()
}

/// Shadow cast into a hole from its rim: reads as a recess.
func innerShadow(_ ctx: CGContext, _ path: CGPath, blur: CGFloat, dy: CGFloat, alpha: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: color(0x000000, alpha))
    let surround = CGMutablePath()
    surround.addRect(CGRect(x: -S, y: -S, width: 3 * S, height: 3 * S))
    surround.addPath(path)
    ctx.addPath(surround)
    ctx.setFillColor(color(0x000000))
    ctx.fillPath(using: .evenOdd)
    ctx.restoreGState()
}

/// Thin light catch along the top inside edge of a shape (iOS 26 glassy rim).
func rimLight(_ ctx: CGContext, _ path: CGPath, width: CGFloat, alpha: CGFloat) {
    let b = path.boundingBoxOfPath
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.addPath(path)
    ctx.setLineWidth(width * 2)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(0, color(0xFFFFFF, alpha)), (0.45, color(0xFFFFFF, 0)), (1, color(0xFFFFFF, alpha * 0.25))]),
        start: CGPoint(x: b.midX, y: b.minY), end: CGPoint(x: b.midX, y: b.maxY), options: extend
    )
    ctx.restoreGState()
}

// MARK: - Palette

let navy = color(0x143552)
let midnight = color(0x1A1D2B)
let wine = color(0x52212D)
let glyphWhite = gradient([(0, color(0xFFFFFF)), (1, color(0xD3D9E5))])

/// The app's controller-screen gradient, run diagonally so both hues show in a square.
func paintBackground(_ ctx: CGContext) {
    ctx.drawLinearGradient(
        gradient([(0, navy), (0.5, midnight), (1, wine)]),
        start: CGPoint(x: 0, y: 0), end: CGPoint(x: S, y: S), options: extend
    )
    let glowCenter = CGPoint(x: S * 0.3, y: -S * 0.05)
    ctx.drawRadialGradient(
        gradient([(0, color(0xFFFFFF, 0.10)), (1, color(0xFFFFFF, 0))]),
        startCenter: glowCenter, startRadius: 0, endCenter: glowCenter, endRadius: S * 0.95, options: []
    )
}

/// A solid white control with a soft drop shadow.
func whiteGlyph(_ ctx: CGContext, _ path: CGPath, shadowBlur: CGFloat, shadowDy: CGFloat, shadowAlpha: CGFloat = 0.45) {
    castShadow(ctx, path, blur: shadowBlur, dy: shadowDy, alpha: shadowAlpha)
    fillVertical(ctx, path, glyphWhite)
}

/// Cut holes through a white surface down to the background, with a recess shadow.
func recess(_ ctx: CGContext, _ holes: CGPath, blur: CGFloat, dy: CGFloat) {
    ctx.saveGState()
    ctx.addPath(holes)
    ctx.clip()
    paintBackground(ctx)
    ctx.restoreGState()
    innerShadow(ctx, holes, blur: blur, dy: dy, alpha: 0.6)
}

// MARK: - Candidates

/// The phone-controller slab: a white phone body in landscape, with the stick and the face
/// buttons cut through to the controller-screen gradient. Local units are centred on the origin;
/// `transform` places it (shadow sizes follow its scale).
func phoneController(_ ctx: CGContext, _ transform: CGAffineTransform) {
    var t = transform
    let k = sqrt(abs(transform.a * transform.d - transform.b * transform.c))
    func placed(_ p: CGPath) -> CGPath { p.copy(using: &t)! }

    let body = CGRect(x: -420, y: -205, width: 840, height: 410)
    let slab = placed(roundedRect(body, 104))
    castShadow(ctx, slab, blur: 70 * k, dy: 30 * k, alpha: 0.55)
    fillVertical(ctx, slab, glyphWhite)
    // A faintly darker screen inside the frame: a phone cue at large sizes that vanishes when small.
    let screen = placed(roundedRect(body.insetBy(dx: 24, dy: 24), 82))
    fillVertical(ctx, screen, gradient([(0, color(0xEEF1F6)), (1, color(0xD5DAE4))]))

    let stickCenter = CGPoint(x: body.minX + 214, y: 0)
    let padCenter = CGPoint(x: body.maxX - 200, y: 0)
    let holes = [circle(stickCenter, 120)] + diamond(padCenter, 96).map { circle($0, 46) }
    recess(ctx, placed(union(holes)), blur: 18 * k, dy: 9 * k)
    whiteGlyph(ctx, placed(circle(stickCenter, 64)), shadowBlur: 16 * k, shadowDy: 7 * k, shadowAlpha: 0.5)
}

/// 1. The phone in landscape *is* the controller.
func candidate1(_ ctx: CGContext) {
    paintBackground(ctx)
    phoneController(ctx, CGAffineTransform(translationX: S / 2, y: S / 2))
}

/// 2. Minimal mark: one thumbstick and the four-button diamond, straight on the app's gradient.
func candidate2(_ ctx: CGContext) {
    paintBackground(ctx)
    let stickCenter = CGPoint(x: 292, y: 512)
    let padCenter = CGPoint(x: 738, y: 512)

    let well = circle(stickCenter, 188)
    fillVertical(ctx, well, gradient([(0, color(0xFFFFFF, 0.19)), (1, color(0xFFFFFF, 0.09))]))
    rimLight(ctx, well, width: 5, alpha: 0.35)
    whiteGlyph(ctx, circle(stickCenter, 112), shadowBlur: 30, shadowDy: 14)
    for p in diamond(padCenter, 128) {
        whiteGlyph(ctx, circle(p, 62), shadowBlur: 22, shadowDy: 10)
    }
}

/// 3. Signal: the phone-controller tilted up toward an implied Mac, two arcs going out to it.
func candidate3(_ ctx: CGContext) {
    paintBackground(ctx)
    let placement = CGAffineTransform(translationX: 432, y: 630).rotated(by: -18 * .pi / 180).scaledBy(x: 0.77, y: 0.77)
    phoneController(ctx, placement)

    let source = CGPoint(x: 623, y: 448)
    let heading: CGFloat = -48 * .pi / 180
    let spread: CGFloat = 36 * .pi / 180
    for radius: CGFloat in [150, 266] {
        let band = arcBand(center: source, radius: radius, width: 60, from: heading - spread, to: heading + spread)
        whiteGlyph(ctx, band, shadowBlur: 22, shadowDy: 10, shadowAlpha: 0.4)
    }
}

// MARK: - Output

func render(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = makeContext(width: Int(S), height: Int(S), opaque: true)
    draw(ctx)
    return ctx.makeImage()!
}

let candidates: [CGImage] = [render(candidate1), render(candidate2), render(candidate3)]
for (i, image) in candidates.enumerated() {
    savePNG(image, outDir.appendingPathComponent("candidate-\(i + 1).png"))
}

/// Downscale like the system does from the single 1024 source.
func scaled(_ image: CGImage, to size: Int) -> CGImage {
    let ctx = makeContext(width: size, height: size, opaque: false, flipped: false)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

func drawIcon(_ ctx: CGContext, _ image: CGImage, at origin: CGPoint, size: Int) {
    let rect = CGRect(origin: origin, size: CGSize(width: size, height: size))
    let small = size == Int(S) ? image : scaled(image, to: size)
    ctx.saveGState()
    ctx.addPath(squircle(rect))
    ctx.clip()
    // The context is flipped; flip the image back so it is drawn upright.
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(small, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    ctx.restoreGState()
}

struct Wallpaper {
    let base: [(CGFloat, CGColor)]
    let blobs: [(CGPoint, CGFloat, CGColor)]  // unit-space centre, unit radius, colour
}

let lightWallpaper = Wallpaper(
    base: [(0, color(0xE9EEF7)), (1, color(0xF7EBE6))],
    blobs: [
        (CGPoint(x: 0.15, y: 0.2), 0.45, color(0xC9D9F2, 0.9)),
        (CGPoint(x: 0.9, y: 0.55), 0.5, color(0xF4D3CC, 0.9)),
        (CGPoint(x: 0.3, y: 0.95), 0.4, color(0xDCD2F0, 0.8)),
    ]
)
let darkWallpaper = Wallpaper(
    base: [(0, color(0x0C1020)), (1, color(0x1A1424))],
    blobs: [
        (CGPoint(x: 0.2, y: 0.25), 0.45, color(0x1E3358, 0.9)),
        (CGPoint(x: 0.85, y: 0.6), 0.5, color(0x3A1E3A, 0.9)),
        (CGPoint(x: 0.4, y: 0.95), 0.35, color(0x15304A, 0.8)),
    ]
)

func paint(_ ctx: CGContext, _ wallpaper: Wallpaper, in rect: CGRect) {
    ctx.saveGState()
    ctx.clip(to: rect)
    ctx.drawLinearGradient(
        gradient(wallpaper.base), start: CGPoint(x: rect.minX, y: rect.minY),
        end: CGPoint(x: rect.maxX, y: rect.maxY), options: extend
    )
    let unit = max(rect.width, rect.height)
    for (center, radius, tint) in wallpaper.blobs {
        let c = CGPoint(x: rect.minX + center.x * rect.width, y: rect.minY + center.y * rect.height)
        ctx.drawRadialGradient(
            gradient([(0, tint), (1, tint.copy(alpha: 0)!)]),
            startCenter: c, startRadius: 0, endCenter: c, endRadius: radius * unit, options: []
        )
    }
    ctx.restoreGState()
}

/// Each candidate per row at 1024, 180, 60 and 40 px, light wallpaper left, dark right.
func contactSheet(_ icons: [CGImage]) -> CGImage {
    let sizes = [1024, 180, 60, 40]
    let gap = 96
    let panelWidth = gap + sizes.reduce(0) { $0 + $1 + gap }
    let height = gap + icons.count * (Int(S) + gap)
    let ctx = makeContext(width: panelWidth * 2, height: height, opaque: true)
    for (panel, wallpaper) in [lightWallpaper, darkWallpaper].enumerated() {
        let x0 = panel * panelWidth
        paint(ctx, wallpaper, in: CGRect(x: x0, y: 0, width: panelWidth, height: height))
        for (row, icon) in icons.enumerated() {
            let rowTop = gap + row * (Int(S) + gap)
            var x = x0 + gap
            for size in sizes {
                let y = rowTop + (Int(S) - size) / 2
                drawIcon(ctx, icon, at: CGPoint(x: x, y: y), size: size)
                x += size + gap
            }
        }
    }
    return ctx.makeImage()!
}

savePNG(contactSheet(candidates), outDir.appendingPathComponent("contact-sheet.png"))

/// Review aid: 60 and 40 px icons on both wallpapers, zoomed 4x with nearest-neighbour.
func smallSizeCheck(_ icons: [CGImage]) -> CGImage {
    let sizes = [180, 60, 40]
    let gap = 24
    let cell = sizes.reduce(0) { $0 + $1 + gap }
    let panelWidth = gap + cell
    let width = 2 * panelWidth
    let height = gap + icons.count * (180 + gap)
    let ctx = makeContext(width: width, height: height, opaque: true)
    for (panel, wallpaper) in [lightWallpaper, darkWallpaper].enumerated() {
        let x0 = panel * panelWidth
        paint(ctx, wallpaper, in: CGRect(x: x0, y: 0, width: panelWidth, height: height))
        for (row, icon) in icons.enumerated() {
            var x = x0 + gap
            for size in sizes {
                let y = gap + row * (180 + gap) + (180 - size) / 2
                drawIcon(ctx, icon, at: CGPoint(x: x, y: y), size: size)
                x += size + gap
            }
        }
    }
    let actual = ctx.makeImage()!
    let zoom = 2
    let big = makeContext(width: width * zoom, height: height * zoom, opaque: true, flipped: false)
    big.interpolationQuality = .none
    big.draw(actual, in: CGRect(x: 0, y: 0, width: width * zoom, height: height * zoom))
    return big.makeImage()!
}

if let checkDir {
    savePNG(smallSizeCheck(candidates), checkDir.appendingPathComponent("small-sizes.png"))
}
print("Wrote candidates and contact sheet to \(outDir.path)")
