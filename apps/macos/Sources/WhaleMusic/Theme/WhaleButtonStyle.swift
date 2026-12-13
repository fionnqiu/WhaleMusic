import SwiftUI

/// Semantic button hierarchy for the whole macOS shell.
///
/// Five roles, one visual language:
/// - `primary`     — the single main action of a screen (accent fill, white label).
/// - `secondary`   — supporting actions (neutral bezel).
/// - `destructive` — irreversible actions (red label + red-tinted bezel).
/// - `tool`        — toolbar / row icon buttons (press tint only, no resting bezel).
/// - `content`     — the label *is* the visual (cards, list rows, transport glyphs); the style
///                   adds only pointer-down response and leaves layout and tint untouched.
///
/// A `Button(role: .destructive)` always renders destructively, whichever style is attached,
/// so callers can add the role and get both the semantics and the visual for free.
///
/// All roles respond on **pointer-down**: `configuration.isPressed` flips the moment the mouse
/// goes down, and the feedback is a critically damped spring (scale + opacity) rather than a
/// timed animation, so a new press can interrupt and retarget it at any point.
///
/// The style deliberately does not set a font, so a caller's `.font(.caption)` or
/// `.controlSize`-adjacent typography survives.
struct WhaleButtonStyle: ButtonStyle {
    enum Role {
        case primary
        case secondary
        case destructive
        case tool
        case content
    }

    let role: Role
    /// Renders an inline spinner over the (invisible) label and blocks interaction while true.
    var isLoading: Bool = false
    /// Compact density for dense rows and sheets.
    var compact: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        // `Button(role: .destructive)` wins over the attached style so the semantic role and
        // the visual treatment can never drift apart.
        let effectiveRole: Role = configuration.role == .destructive ? .destructive : role
        let pressed = configuration.isPressed && isEnabled && !isLoading
        let tint = foreground(for: effectiveRole)

        ZStack {
            // `.tool`, `.secondary` and `.content` leave the label's own color alone so a
            // caller can tint an icon (heart, warning triangle) without the style fighting it.
            if let tint {
                configuration.label
                    .foregroundStyle(tint)
                    .opacity(isLoading ? 0 : 1)
            } else {
                configuration.label
                    .opacity(isLoading ? 0 : 1)
            }
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(tint ?? .primary)
            }
        }
        .padding(.horizontal, horizontalPadding(for: effectiveRole))
        .padding(.vertical, verticalPadding(for: effectiveRole))
        .frame(minHeight: minHeight(for: effectiveRole))
        .background(background(for: effectiveRole, pressed: pressed))
        .overlay(border(for: effectiveRole))
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        // Pointer-down response: slight scale + opacity dip. Critically damped, so it settles
        // without bounce and a new press retargets it from the current presented value.
        .scaleEffect(pressed && !reduceMotion ? pressScale(for: effectiveRole) : 1.0)
        .opacity(isEnabled ? (pressed ? pressedOpacity(for: effectiveRole) : 1.0) : 0.38)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive), value: pressed)
        .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive), value: isEnabled)
        .allowsHitTesting(!isLoading)
        // Status feedback for screen readers: an in-flight operation announces itself instead of
        // looking like an idle button.
        .accessibilityValue(isLoading ? "进行中" : "")
    }

    // MARK: - Metrics

    private var radius: CGFloat {
        compact ? 6 : 7
    }

    /// `content` must not add chrome padding — the label already carries its own layout.
    private func horizontalPadding(for role: Role) -> CGFloat {
        role == .content ? 0 : (compact ? 9 : 12)
    }

    private func verticalPadding(for role: Role) -> CGFloat {
        role == .content ? 0 : (compact ? 4 : 6)
    }

    private func minHeight(for role: Role) -> CGFloat? {
        role == .content ? nil : (compact ? 24 : 28)
    }

    private func pressScale(for role: Role) -> CGFloat {
        role == .content ? 0.985 : 0.97
    }

    private func pressedOpacity(for role: Role) -> Double {
        role == .content ? 0.72 : 0.80
    }

    // MARK: - Appearance

    /// `.tool`, `.secondary` and `.content` deliberately do not force a color so callers can tint
    /// an icon (heart, warning triangle) without the style fighting them.
    private func foreground(for role: Role) -> Color? {
        switch role {
        case .primary: return .white
        case .destructive: return .red
        case .secondary, .tool, .content: return nil
        }
    }

    @ViewBuilder
    private func background(for role: Role, pressed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        switch role {
        case .primary:
            shape.fill(WhaleTheme.accentColor.opacity(pressed ? 0.86 : 1.0))
        case .secondary:
            shape.fill(Color.primary.opacity(pressed ? 0.14 : 0.07))
        case .destructive:
            shape.fill(Color.red.opacity(pressed ? 0.18 : 0.09))
        case .tool:
            shape.fill(Color.primary.opacity(pressed ? 0.10 : 0.0))
        case .content:
            EmptyView()
        }
    }

    @ViewBuilder
    private func border(for role: Role) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        switch role {
        case .primary, .tool, .content:
            EmptyView()
        case .secondary:
            shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
        case .destructive:
            shape.strokeBorder(Color.red.opacity(0.28), lineWidth: 0.5)
        }
    }
}

extension ButtonStyle where Self == WhaleButtonStyle {
    /// The single main action of the current screen. Use at most one per screen.
    static var whalePrimary: WhaleButtonStyle { WhaleButtonStyle(role: .primary) }
    /// Supporting actions.
    static var whaleSecondary: WhaleButtonStyle { WhaleButtonStyle(role: .secondary) }
    /// Irreversible actions.
    static var whaleDestructive: WhaleButtonStyle { WhaleButtonStyle(role: .destructive) }
    /// Toolbar / row icon buttons.
    static var whaleTool: WhaleButtonStyle { WhaleButtonStyle(role: .tool) }
    /// The label is the whole visual (cards, rows, transport glyphs) — press response only.
    static var whaleContent: WhaleButtonStyle { WhaleButtonStyle(role: .content) }

    static func whalePrimary(compact: Bool) -> WhaleButtonStyle {
        WhaleButtonStyle(role: .primary, compact: compact)
    }

    static func whaleSecondary(compact: Bool) -> WhaleButtonStyle {
        WhaleButtonStyle(role: .secondary, compact: compact)
    }

    static func whaleDestructive(compact: Bool) -> WhaleButtonStyle {
        WhaleButtonStyle(role: .destructive, compact: compact)
    }

    static func whaleTool(compact: Bool) -> WhaleButtonStyle {
        WhaleButtonStyle(role: .tool, compact: compact)
    }

    /// Semantic style with an inline progress state for asynchronous actions. The label stays
    /// in the layout (invisible) so the row does not reflow while the operation runs.
    static func whaleLoading(
        _ role: WhaleButtonStyle.Role,
        isLoading: Bool,
        compact: Bool = false
    ) -> WhaleButtonStyle {
        WhaleButtonStyle(role: role, isLoading: isLoading, compact: compact)
    }
}
