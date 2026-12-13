import AppKit
import CoreGraphics
import SwiftUI

/// Native SwiftUI shape rendering the canonical 64×64 "Whale Tail × Soundwave" mark
/// so in-app lockups, empty states, and Dock icons share identical vector geometry.
struct WhaleMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 64.0
        let ox = rect.midX - 32.0 * s
        let oy = rect.midY - 32.0 * s

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()
        // Symmetric flowing whale tail silhouette
        path.move(to: pt(32, 50))
        path.addCurve(to: pt(24.5, 31.8), control1: pt(32, 42.5), control2: pt(29.5, 36.2))
        path.addCurve(to: pt(9, 20.5), control1: pt(19.8, 27.6), control2: pt(12.2, 26.2))
        path.addCurve(to: pt(11.8, 15.1), control1: pt(7.4, 17.6), control2: pt(8.8, 14.5))
        path.addCurve(to: pt(29.2, 28.4), control1: pt(18.5, 16.5), control2: pt(24.5, 21.8))
        path.addCurve(to: pt(32, 33.4), control1: pt(30.3, 30.0), control2: pt(31.3, 31.6))
        path.addCurve(to: pt(34.8, 28.4), control1: pt(32.7, 31.6), control2: pt(33.7, 30.0))
        path.addCurve(to: pt(52.2, 15.1), control1: pt(39.5, 21.8), control2: pt(45.5, 16.5))
        path.addCurve(to: pt(55, 20.5), control1: pt(55.2, 14.5), control2: pt(56.6, 17.6))
        path.addCurve(to: pt(39.5, 31.8), control1: pt(51.8, 26.2), control2: pt(44.2, 27.6))
        path.addCurve(to: pt(32, 50), control1: pt(34.5, 36.2), control2: pt(32, 42.5))
        path.closeSubpath()

        // Three centered acoustic wave bars above the tail notch
        path.addRoundedRect(
            in: CGRect(x: ox + 29.5 * s, y: oy + 10.0 * s, width: 5.0 * s, height: 16.0 * s),
            cornerSize: CGSize(width: 2.5 * s, height: 2.5 * s)
        )
        path.addRoundedRect(
            in: CGRect(x: ox + 21.0 * s, y: oy + 13.5 * s, width: 4.4 * s, height: 9.5 * s),
            cornerSize: CGSize(width: 2.2 * s, height: 2.2 * s)
        )
        path.addRoundedRect(
            in: CGRect(x: ox + 38.6 * s, y: oy + 13.5 * s, width: 4.4 * s, height: 9.5 * s),
            cornerSize: CGSize(width: 2.2 * s, height: 2.2 * s)
        )
        return path
    }
}

/// Loads bundled high-resolution brand artwork (`AppIcon.png` and transparent `WhaleLogoCutout.png`).
private enum WhaleBrandResources {
    static let cutoutImage: NSImage? = {
        guard let url = Bundle.module.url(forResource: "WhaleLogoCutout", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()

    static let appIconImage: NSImage? = {
        guard let url = Bundle.module.url(forResource: "AppIcon", withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }()
}

/// Transparent cutout brand logo rendered inside sidebar lockups, empty states, and settings.
struct WhaleAppIconView: View {
    var size: CGFloat = 48

    var body: some View {
        if let cutout = WhaleBrandResources.cutoutImage {
            Image(nsImage: cutout)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .shadow(color: WhaleTheme.accentColor.opacity(0.18), radius: size * 0.12, y: size * 0.04)
        } else {
            let radius = size * 0.24
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            ZStack {
                shape.fill(WhaleTheme.brandGradient)
                WhaleMarkShape()
                    .fill(.white)
                    .frame(width: size * 0.68, height: size * 0.68)
            }
            .frame(width: size, height: size)
            .shadow(color: WhaleTheme.accentColor.opacity(0.24), radius: size * 0.16, y: size * 0.06)
        }
    }
}

/// Horizontal WhaleMusic brand lockup rendered at the top of the macOS sidebar and Settings header.
struct WhaleBrandLockup: View {
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            WhaleAppIconView(size: compact ? 26 : 42)
            VStack(alignment: .leading, spacing: 1) {
                Text("WhaleMusic")
                    .font(compact ? .subheadline.weight(.bold) : .title3.weight(.bold))
                if !compact {
                    Text("纯本地跨端 Hi-Fi")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Generates a crisp Dock / App icon at runtime (also used by `swift run` launches
/// where no `.app` bundle Info.plist icon exists yet), backed by the bundled `AppIcon.png`.
enum WhaleDockIconFactory {
    static func makeIconImage(pixelSize: Int = 512) -> NSImage {
        let size = CGFloat(pixelSize)
        if let bundled = WhaleBrandResources.appIconImage,
           let cgSrc = bundled.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            if let ctx = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(cgSrc, in: CGRect(x: 0, y: 0, width: size, height: size))
                if let resized = ctx.makeImage() {
                    return NSImage(cgImage: resized, size: NSSize(width: size, height: size))
                }
            }
            return bundled
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: size, height: size))
        }

        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        // Flip Y so (0, 0) matches top-left vector coordinates and the whale tail faces upright.
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: 1, y: -1)

        let inset = size * 0.095
        let tileRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let radius = tileRect.width * 0.225
        let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        let startColor = CGColor(colorSpace: colorSpace, components: [0.204, 0.635, 1.0, 1.0])!
        let endColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.278, 0.8, 1.0])!
        let gradient = CGGradient(colorsSpace: colorSpace, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0])!

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -size * 0.014),
            blur: size * 0.032,
            color: CGColor(colorSpace: colorSpace, components: [0.0, 0.14, 0.45, 0.34])!
        )
        ctx.addPath(tilePath)
        ctx.setFillColor(endColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: tileRect.minX + tileRect.width * 0.12, y: tileRect.minY),
            end: CGPoint(x: tileRect.maxX - tileRect.width * 0.12, y: tileRect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )

        let rimPath = CGPath(roundedRect: tileRect.insetBy(dx: 1, dy: 1), cornerWidth: radius - 1, cornerHeight: radius - 1, transform: nil)
        ctx.addPath(rimPath)
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.34])!)
        ctx.setLineWidth(max(1.0, size * 0.004))
        ctx.strokePath()
        ctx.restoreGState()

        let markSize = tileRect.width * 0.68
        let markOrigin = CGPoint(x: (size - markSize) / 2.0, y: (size - markSize) / 2.0)
        let s = markSize / 64.0

        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: markOrigin.x + x * s, y: markOrigin.y + y * s)
        }

        let tail = CGMutablePath()
        tail.move(to: p(32, 50))
        tail.addCurve(to: p(24.5, 31.8), control1: p(32, 42.5), control2: p(29.5, 36.2))
        tail.addCurve(to: p(9, 20.5), control1: p(19.8, 27.6), control2: p(12.2, 26.2))
        tail.addCurve(to: p(11.8, 15.1), control1: p(7.4, 17.6), control2: p(8.8, 14.5))
        tail.addCurve(to: p(29.2, 28.4), control1: p(18.5, 16.5), control2: p(24.5, 21.8))
        tail.addCurve(to: p(32, 33.4), control1: p(30.3, 30.0), control2: p(31.3, 31.6))
        tail.addCurve(to: p(34.8, 28.4), control1: p(32.7, 31.6), control2: p(33.7, 30.0))
        tail.addCurve(to: p(52.2, 15.1), control1: p(39.5, 21.8), control2: p(45.5, 16.5))
        tail.addCurve(to: p(55, 20.5), control1: p(55.2, 14.5), control2: p(56.6, 17.6))
        tail.addCurve(to: p(39.5, 31.8), control1: p(51.8, 26.2), control2: p(44.2, 27.6))
        tail.addCurve(to: p(32, 50), control1: p(34.5, 36.2), control2: p(32, 42.5))
        tail.closeSubpath()

        let white = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!
        ctx.setFillColor(white)
        ctx.addPath(tail)
        ctx.fillPath()

        ctx.addPath(CGPath(roundedRect: CGRect(x: markOrigin.x + 29.5 * s, y: markOrigin.y + 10.0 * s, width: 5.0 * s, height: 16.0 * s), cornerWidth: 2.5 * s, cornerHeight: 2.5 * s, transform: nil))
        ctx.fillPath()
        ctx.setAlpha(0.92)
        ctx.addPath(CGPath(roundedRect: CGRect(x: markOrigin.x + 21.0 * s, y: markOrigin.y + 13.5 * s, width: 4.4 * s, height: 9.5 * s), cornerWidth: 2.2 * s, cornerHeight: 2.2 * s, transform: nil))
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: CGRect(x: markOrigin.x + 38.6 * s, y: markOrigin.y + 13.5 * s, width: 4.4 * s, height: 9.5 * s), cornerWidth: 2.2 * s, cornerHeight: 2.2 * s, transform: nil))
        ctx.fillPath()

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: NSSize(width: size, height: size))
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }
}
