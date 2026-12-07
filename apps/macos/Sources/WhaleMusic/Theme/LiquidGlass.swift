import AppKit
import CoreImage
import SwiftUI

/// Design constants establishing concentric corner radii across cards, sheets, and nested controls.
enum WhaleRadius {
    static let windowCard: CGFloat = 20
    static let innerControl: CGFloat = 12
    static let artworkLarge: CGFloat = 18
    static let artworkSmall: CGFloat = 10
    static let floatingPill: CGFloat = 28
}

/// Applies native macOS 26+ Liquid Glass when available, falling back to `.ultraThinMaterial`
/// with a specular hairline border on macOS 14–15 so the UI preserves translucent depth.
struct WhaleGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape
                )
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
        }
    }
}

/// Applies capsule-shaped Liquid Glass suited for floating toolbars and the bottom playback bar.
struct WhaleGlassCapsuleModifier: ViewModifier {
    let interactive: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: Capsule()
                )
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.22), radius: 18, x: 0, y: 8)
        }
    }
}

/// Groups sibling glass elements into a shared `GlassEffectContainer` on macOS 26+
/// so adjacent pills/buttons optically merge and refract coherently.
struct WhaleGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    func whaleGlassCard(cornerRadius: CGFloat = WhaleRadius.windowCard, interactive: Bool = false) -> some View {
        modifier(WhaleGlassCardModifier(cornerRadius: cornerRadius, interactive: interactive))
    }

    func whaleGlassCapsule(interactive: Bool = true) -> some View {
        modifier(WhaleGlassCapsuleModifier(interactive: interactive))
    }
}

/// Extracts primary and secondary colors from album artwork using CoreImage (`CIAreaAverage`)
/// plus a secondary quadrant sample so ambient radial gradients mirror the cover palette.
enum DominantColorExtractor {
    private static let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    static func extractColors(from image: NSImage) -> (primary: Color, secondary: Color) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return (.accentColor.opacity(0.6), .indigo.opacity(0.45))
        }
        let ciImage = CIImage(cgImage: cgImage)
        let extent = ciImage.extent
        let primary = averageColor(of: ciImage, in: extent) ?? NSColor.systemIndigo
        // Sample the upper-right quadrant for a complementary secondary gradient stop.
        let secondaryRect = CGRect(
            x: extent.midX,
            y: extent.midY,
            width: max(1, extent.width / 2),
            height: max(1, extent.height / 2)
        )
        let secondary = averageColor(of: ciImage, in: secondaryRect) ?? primary
        return (Color(nsColor: boostVibrancy(primary)), Color(nsColor: boostVibrancy(secondary)))
    }

    private static func averageColor(of image: CIImage, in rect: CGRect) -> NSColor? {
        guard let filter = CIFilter(
            name: "CIAreaAverage",
            parameters: [
                kCIInputImageKey: image,
                kCIInputExtentKey: CIVector(cgRect: rect)
            ]
        ),
        let output = filter.outputImage else {
            return nil
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        ciContext.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        return NSColor(
            calibratedRed: CGFloat(bitmap[0]) / 255.0,
            green: CGFloat(bitmap[1]) / 255.0,
            blue: CGFloat(bitmap[2]) / 255.0,
            alpha: 1.0
        )
    }

    /// Prevents muddy grey backgrounds on dark/monochrome covers by gently clamping brightness and saturation.
    private static func boostVibrancy(_ color: NSColor) -> NSColor {
        guard let hsb = color.usingColorSpace(.deviceRGB) else { return color }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        hsb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let adjustedSat = min(0.85, max(0.28, s * 1.25))
        let adjustedBri = min(0.72, max(0.24, b))
        return NSColor(hue: h, saturation: adjustedSat, brightness: adjustedBri, alpha: 1.0)
    }
}

/// Ambient dynamic aura rendered behind Now Playing and artwork headers.
struct AlbumArtworkAura: View {
    let artworkUrl: String?
    @State private var primaryColor: Color = .indigo
    @State private var secondaryColor: Color = .cyan

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor).opacity(0.92),
                    primaryColor.opacity(0.28)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [primaryColor.opacity(0.55), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 520
            )
            RadialGradient(
                colors: [secondaryColor.opacity(0.42), .clear],
                center: .bottomTrailing,
                startRadius: 40,
                endRadius: 540
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.7), value: primaryColor)
        .animation(.easeInOut(duration: 0.7), value: secondaryColor)
        .task(id: artworkUrl) {
            await loadAuraColors()
        }
    }

    private func loadAuraColors() async {
        guard let artworkUrl, let url = URL(string: artworkUrl) else {
            primaryColor = .indigo
            secondaryColor = .teal
            return
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let image = NSImage(data: data) {
                let extracted = DominantColorExtractor.extractColors(from: image)
                primaryColor = extracted.primary
                secondaryColor = extracted.secondary
            }
        } catch {
            // Keep graceful fallback palette if cover art is unreachable.
            primaryColor = .indigo
            secondaryColor = .blue
        }
    }
}

/// Shared asynchronous artwork view with concentric rounding and placeholder fallback.
struct TrackArtworkView: View {
    let urlString: String?
    var size: CGFloat = 44
    var cornerRadius: CGFloat = WhaleRadius.artworkSmall

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if let urlString, let url = URL(string: urlString), !urlString.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    case .failure, .empty:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [.accentColor.opacity(0.32), .secondary.opacity(0.22)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: max(12, size * 0.36), weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}
