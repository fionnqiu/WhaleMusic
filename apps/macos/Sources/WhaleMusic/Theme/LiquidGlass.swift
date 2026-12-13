import AppKit
import CoreImage
import SwiftUI

/// Unified cross-platform WhaleMusic Deep Whale Blue theme tokens and spring curves.
enum WhaleTheme {
    /// Adaptive Deep Whale Blue accent (`#0A66FF` light / `#3B9EFF` dark) matching HarmonyOS 7 tokens.
    static let accentColor = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(calibratedRed: 0.231, green: 0.620, blue: 1.0, alpha: 1.0)
            : NSColor(calibratedRed: 0.039, green: 0.400, blue: 1.0, alpha: 1.0)
    })

    static let accentSoft = accentColor.opacity(0.14)

    static let brandGradient = LinearGradient(
        colors: [
            Color(red: 0.204, green: 0.635, blue: 1.0), // #34A2FF
            Color(red: 0.0, green: 0.278, blue: 0.8)    // #0047CC
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // Apple "Designing Fluid Interfaces": springs are the default, and they must be
    // critically damped (no overshoot) unless the gesture itself carries inertia
    // (fling / drag release). `response` stays inside the 0.3–0.4 s band so a new input
    // can retarget the spring from its current presented value instead of waiting it out.
    static let springTransition: Animation = .spring(response: 0.36, dampingFraction: 1.0)
    static let springInteractive: Animation = .spring(response: 0.32, dampingFraction: 1.0)
    /// Selection indicator (segmented control) — same critically damped family, slightly snappier.
    static let springIndicator: Animation = .spring(response: 0.34, dampingFraction: 1.0)

    /// Reduced-motion substitute: a short cross-fade. Never `nil`, because `nil` makes the
    /// state change instantaneous with no transition at all, which reads as a glitch.
    static let reducedMotionFade: Animation = .easeInOut(duration: 0.16)

    /// Resolves the animation to use for a state change, honoring `accessibilityReduceMotion`.
    static func motion(_ reduceMotion: Bool, _ animation: Animation = springTransition) -> Animation {
        reduceMotion ? reducedMotionFade : animation
    }
}

/// Design constants establishing concentric corner radii across cards, sheets, and nested controls.
enum WhaleRadius {
    static let windowCard: CGFloat = 18
    static let innerControl: CGFloat = 12
    static let artworkLarge: CGFloat = 18
    static let artworkSmall: CGFloat = 10
    static let floatingPill: CGFloat = 28
}

/// Shared text styles. Hierarchy comes from the weight + size + tracking combination rather than
/// size alone, and tracking tightens as the size grows (Apple's optical sizing guidance).
enum WhaleTypography {
    /// Page title. Tight negative tracking keeps large text from looking loose.
    static let pageTitle = Font.system(size: 22, weight: .bold)
    static let pageTitleTracking: CGFloat = -0.4

    /// Section / card title.
    static let sectionTitle = Font.system(size: 15, weight: .semibold)
    static let sectionTitleTracking: CGFloat = -0.15

    /// Row label inside a settings group — semibold so the label column reads as a label,
    /// not as body copy.
    static let rowLabel = Font.system(size: 13, weight: .medium)

    /// Secondary explanatory copy under a row label.
    static let rowFootnote = Font.system(size: 11, weight: .regular)

    /// Inline status / badge text.
    static let badge = Font.system(size: 10, weight: .semibold)
}

/// Content-layer surface card modifier following Apple HIG Liquid Glass layer discipline:
/// Liquid Glass belongs solely on the floating functional layer, while content cards use clean
/// native semantic surfaces (`controlBackgroundColor`) with optional hover/press spring response.
struct WhaleGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                Color(nsColor: .controlBackgroundColor).opacity(interactive && isHovered ? 1.0 : 0.88),
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    interactive && isHovered
                        ? WhaleTheme.accentColor.opacity(0.32)
                        : Color.primary.opacity(0.08),
                    lineWidth: interactive && isHovered ? 1.0 : 0.75
                )
            )
            .scaleEffect(interactive && isHovered && !reduceMotion ? 1.012 : 1.0)
            .shadow(
                color: .black.opacity(interactive && isHovered ? 0.12 : 0.05),
                radius: interactive && isHovered ? 12 : 6,
                x: 0,
                y: interactive && isHovered ? 5 : 2
            )
            .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive), value: isHovered)
            .onHover { hovering in
                if interactive {
                    isHovered = hovering
                }
            }
    }
}

/// Functional-layer capsule Liquid Glass modifier for floating toolbars, search pills,
/// standalone download entry, and the bottom playback bar. Honors `accessibilityReduceTransparency`.
struct WhaleGlassCapsuleModifier: ViewModifier {
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color.primary.opacity(0.20), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
        } else if #available(macOS 26.0, *) {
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
                .shadow(color: .black.opacity(0.20), radius: 16, x: 0, y: 6)
        }
    }
}

/// Functional-layer rounded Liquid Glass modifier for floating overlays (e.g. search banner).
struct WhaleFloatingGlassModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.20), lineWidth: 1))
                .shadow(color: .black.opacity(0.16), radius: 14, x: 0, y: 6)
        } else if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.18), radius: 16, x: 0, y: 8)
        }
    }
}

/// Groups sibling floating glass elements into a shared `GlassEffectContainer` on macOS 26+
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

    func whaleFloatingGlass(cornerRadius: CGFloat = WhaleRadius.windowCard) -> some View {
        modifier(WhaleFloatingGlassModifier(cornerRadius: cornerRadius))
    }
}

/// Extracts primary and secondary colors from album artwork using CoreImage (`CIAreaAverage`)
/// plus a secondary quadrant sample so ambient radial gradients mirror the cover palette.
enum DominantColorExtractor {
    private static let ciContext = CIContext(options: [.workingColorSpace: NSNull()])

    static func extractColors(from image: NSImage) -> (primary: Color, secondary: Color) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return (WhaleTheme.accentColor.opacity(0.6), Color.cyan.opacity(0.45))
        }
        let ciImage = CIImage(cgImage: cgImage)
        let extent = ciImage.extent
        let primary = averageColor(of: ciImage, in: extent) ?? NSColor.systemBlue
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
    @State private var primaryColor: Color = WhaleTheme.accentColor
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
            primaryColor = WhaleTheme.accentColor
            secondaryColor = .cyan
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
            // Keep graceful Deep Whale Blue fallback palette if cover art is unreachable.
            primaryColor = WhaleTheme.accentColor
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
                colors: [WhaleTheme.accentColor.opacity(0.28), Color.cyan.opacity(0.18)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: max(12, size * 0.36), weight: .medium))
                .foregroundStyle(WhaleTheme.accentColor)
        }
    }
}
