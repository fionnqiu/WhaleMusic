import SwiftUI

/// One selectable segment. `symbolName` is optional so a control can be text-only,
/// icon + text, or (with an empty title) icon-only.
///
/// `id` is the stable identity used for selection matching and frame measurement; `title` is
/// only what the user reads. Callers whose items carry a real identifier (plugin ids, enum
/// cases) must pass it via `init(id:title:)` — keying on the title silently breaks selection
/// as soon as two items share a name or a label is reworded.
struct WhaleSegment: Identifiable, Hashable {
    let id: String
    let title: String
    var symbolName: String?

    /// Title-keyed convenience for closed sets whose labels are guaranteed unique
    /// (fixed enum cases, hand-written option lists).
    init(_ title: String, symbolName: String? = nil) {
        self.id = title
        self.title = title
        self.symbolName = symbolName
    }

    /// Explicit identity for dynamic sets (e.g. plugin lists) where names may collide.
    init(id: String, title: String, symbolName: String? = nil) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
    }
}

/// Per-segment frame reports, keyed by `instanceId::segmentId` so a control nested inside
/// another control never reads its parent's measurements.
private struct WhaleSegmentFramePreference: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Unified segmented selector replacing every `Picker(...).pickerStyle(.segmented)` in the app.
///
/// Design rules it implements (Apple, *Designing Fluid Interfaces*):
/// - **Response** — press feedback is bound to pointer-down (`configuration.isPressed` from the
///   button style), never to pointer-up.
/// - **Behavior over animation** — the selection indicator travels on a critically damped spring:
///   no overshoot, and no fixed duration that a new input has to wait out.
/// - **Interruptibility** — the indicator is a single always-present view whose frame is a pure
///   function of the selection, so a rapid second tap retargets the same spring from the current
///   presented value instead of restarting or queuing an animation.
/// - **Reduced motion** — the indicator cross-fades into place instead of travelling.
/// - **Layer discipline** — the indicator is drawn in the track's own background layer, below
///   every segment label, so it can never occlude text while moving.
///
/// Width is content-adaptive; callers never pass a `frame(width:)`.
struct WhaleSegmentedControl<Value: Hashable>: View {
    let segments: [WhaleSegment]
    @Binding var selection: Value
    let value: (WhaleSegment) -> Value
    /// Accessibility label for the whole control; each segment contributes its own title.
    var accessibilityLabel: String = ""
    /// Renders the indicator with the app accent fill (top-level navigation bars).
    var prominent: Bool = false

    @State private var frames: [String: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Stable identity for this control instance, used to scope both the named coordinate space
    /// and the preference keys.
    @State private var instanceId = UUID().uuidString

    init(
        segments: [WhaleSegment],
        selection: Binding<Value>,
        value: @escaping (WhaleSegment) -> Value,
        accessibilityLabel: String = "",
        prominent: Bool = false
    ) {
        self.segments = segments
        self._selection = selection
        self.value = value
        self.accessibilityLabel = accessibilityLabel
        self.prominent = prominent
    }

    private var trackSpace: String { "whale.segment.track.\(instanceId)" }

    private var selectedSegment: WhaleSegment? {
        segments.first { value($0) == selection }
    }

    private var selectedFrame: CGRect? {
        guard let selectedSegment else { return nil }
        return frames[frameKey(for: selectedSegment)]
    }

    private func frameKey(for segment: WhaleSegment) -> String {
        "\(instanceId)::\(segment.id)"
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                segmentButton(segment)
            }
        }
        .padding(2)
        .background {
            ZStack(alignment: .topLeading) {
                trackBackground
                indicator
            }
        }
        .coordinateSpace(name: trackSpace)
        .onPreferenceChange(WhaleSegmentFramePreference.self) { reported in
            // Only keep this instance's measurements, and only write state when something
            // actually changed so a redundant preference pass cannot invalidate the view again.
            let mine = reported.filter { $0.key.hasPrefix("\(instanceId)::") }
            if mine != frames {
                frames = mine
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Indicator

    /// Single indicator whose frame is a pure function of the selected segment.
    ///
    /// The measured frames are kept in state, so SwiftUI animates the `.frame` / `.offset`
    /// changes on the critically damped spring while the view identity stays stable. Because the
    /// indicator is never inserted or removed, a rapid second tap simply retargets the running
    /// spring from the current presented frame — that is what makes the control interruptible.
    ///
    /// Reduced motion swaps the travelling spring for a cross-fade: the identity then changes
    /// with the selection, so the new indicator fades in while the old one fades out, with no
    /// displacement at all.
    @ViewBuilder
    private var indicator: some View {
        if let frame = selectedFrame, frame.width > 0 {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(indicatorFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(reduceTransparency ? 0.18 : 0.08), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.10), radius: 2, x: 0, y: 1)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)

            if reduceMotion {
                shape
                    .id(selection)
                    .transition(.opacity)
            } else {
                shape
                    .animation(WhaleTheme.springIndicator, value: selection)
                    .animation(WhaleTheme.springIndicator, value: frame)
            }
        }
    }

    // MARK: - Segment

    private func segmentButton(_ segment: WhaleSegment) -> some View {
        let isSelected = selection == value(segment)

        return Button {
            // Selection changes inside the spring transaction so the indicator retargets from
            // wherever it currently sits rather than jumping.
            withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springIndicator)) {
                selection = value(segment)
            }
        } label: {
            HStack(spacing: 5) {
                if let symbolName = segment.symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 11, weight: .semibold))
                }
                if !segment.title.isEmpty {
                    Text(segment.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .tracking(isSelected ? -0.05 : 0)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isSelected ? selectedForeground : Color.primary.opacity(0.72))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .preference(
                            key: WhaleSegmentFramePreference.self,
                            value: [frameKey(for: segment): proxy.frame(in: .named(trackSpace))]
                        )
                }
            }
        }
        // `.plain` keeps AppKit's own push-button bezel off; `WhaleSegmentButtonStyle` supplies
        // the pointer-down response instead.
        .buttonStyle(WhaleSegmentButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(segment.title.isEmpty ? (segment.symbolName ?? "") : segment.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        // Left / right arrows move the selection while the control holds keyboard focus.
        .onKeyPress(.leftArrow) { moveSelection(by: -1) }
        .onKeyPress(.rightArrow) { moveSelection(by: 1) }
    }

    // MARK: - Keyboard

    /// Moves the selection by `offset` segments, clamped at the ends. Always returns `.handled`
    /// so the arrow key does not additionally scroll an enclosing scroll view.
    private func moveSelection(by offset: Int) -> KeyPress.Result {
        guard let currentIndex = segments.firstIndex(where: { value($0) == selection }) else {
            return .ignored
        }
        let nextIndex = currentIndex + offset
        guard segments.indices.contains(nextIndex) else { return .handled }
        withAnimation(WhaleTheme.motion(reduceMotion, WhaleTheme.springIndicator)) {
            selection = value(segments[nextIndex])
        }
        return .handled
    }

    // MARK: - Surfaces

    private var trackBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(reduceTransparency ? 0.10 : 0.06))
    }

    /// Content-layer surface, never glass: a segmented control is an in-content control, so it
    /// uses a semantic surface plus a small elevation shadow.
    private var indicatorFill: Color {
        prominent ? WhaleTheme.accentColor : Color(nsColor: .controlBackgroundColor)
    }

    private var selectedForeground: Color {
        prominent ? .white : Color.primary
    }
}

/// Press feedback for one segment: it reacts on pointer-down, not on release, with an opacity
/// dip. There is deliberately no scale so the feedback never fights the indicator's geometry.
private struct WhaleSegmentButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.62 : 1.0)
            .animation(WhaleTheme.motion(reduceMotion, WhaleTheme.springInteractive), value: configuration.isPressed)
    }
}

extension WhaleSegmentedControl where Value == String {
    /// Convenience for the common "segment id is the value" case.
    init(
        segments: [WhaleSegment],
        selection: Binding<String>,
        accessibilityLabel: String = "",
        prominent: Bool = false
    ) {
        self.init(
            segments: segments,
            selection: selection,
            value: { $0.id },
            accessibilityLabel: accessibilityLabel,
            prominent: prominent
        )
    }
}
