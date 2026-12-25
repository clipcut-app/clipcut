import ClipCutDesign
import SwiftUI

/// The inspector: the background, the frame around the recording, and the cursor. It
/// never scrolls: its sections fit the smallest window.
struct InspectorView: View {
    let inspector: InspectorModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s6) {
            InspectorSection(title: "Background", detail: inspector.swatchName) {
                SwatchPicker(inspector: inspector)
            }
            InspectorSection(title: "Frame") {
                VStack(spacing: Spacing.s4) {
                    RulerSlider(inspector: inspector, slider: .padding, label: "Padding", marks: 16)
                    RulerSlider(inspector: inspector, slider: .corners, label: "Corners", marks: 16)
                }
            }
            InspectorSection(title: "Cursor") {
                if !inspector.editor.hasPointerData {
                    Text("No pointer data in this recording. The cursor can't be resized or followed.")
                        .textStyle(Typography.label)
                        .foregroundStyle(Color(Palette.textSecondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: Spacing.s4) {
                    RulerSlider(inspector: inspector, slider: .cursorSize, label: "Size", marks: 8)
                        .disabled(!inspector.isEnabled(.cursorSize))
                    ZoomToggle(inspector: inspector)
                        .disabled(!inspector.canSetZoom)
                }
            }
        }
        .padding([.horizontal, .top], Spacing.s6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(Palette.bench100))
        // Nothing can be typed once the movie turns out to be unreadable.
        .onChange(of: inspector.editor.takesEdits) { _, takesEdits in
            if !takesEdits { inspector.cancelTyping() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector")
    }
}

/// A group of controls under its edge label, with what is chosen at the row's right.
private struct InspectorSection<Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack {
                Text(title).accessibilityAddTraits(.isHeader)
                Spacer()
                if let detail { Text(detail) }
            }
            .textStyle(Typography.edge)
            .foregroundStyle(Color(Palette.textMuted))
            content
        }
    }
}

/// Six backgrounds in a row. The marker box is round the chosen one and travels to the
/// next. One stop for Tab: the arrows move and choose in one press.
private struct SwatchPicker: View {
    let inspector: InspectorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    private static let gap = Spacing.s2
    /// From a swatch's edge to the outside of the marker box round it.
    private static let boxOutset = Strokes.focusOffset + Strokes.mark

    var body: some View {
        let chosen = inspector.swatch
        HStack(spacing: Self.gap) {
            ForEach(BackgroundSwatch.allCases, id: \.self) { swatch in
                Rectangle()
                    .fill(Color(swatch))
                    .overlay { EdgeBox() }
                    .aspectRatio(1, contentMode: .fit)
                    .contentShape(Rectangle())
                    .onTapGesture { inspector.choose(swatch) }
                    .help(swatch.name)
            }
        }
        .overlay {
            GeometryReader { row in
                let count = Double(BackgroundSwatch.allCases.count)
                let side = (row.size.width - Self.gap * (count - 1)) / count
                if let chosen {
                    Rectangle()
                        .strokeBorder(Color(Palette.selection), lineWidth: Strokes.mark)
                        .padding(-Self.boxOutset)
                        .overlay {
                            if isFocused { FocusBox(outset: Self.boxOutset) }
                        }
                        .frame(width: side, height: side)
                        .offset(x: Double(chosen.rawValue) * (side + Self.gap))
                        .animation(reduceMotion ? nil : .clamp(), value: chosen)
                } else if isFocused {
                    FocusBox()
                }
            }
            .allowsHitTesting(false)
        }
        .focusable(interactions: .activate)
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let isForward = press.key == .rightArrow || press.key == .downArrow
            inspector.chooseNextSwatch(forward: isForward, isRepeat: press.phase == .repeat)
            return .handled
        }
        .accessibilityRepresentation {
            let choice = Binding<BackgroundSwatch?> {
                inspector.swatch
            } set: {
                if let swatch = $0 { inspector.choose(swatch) }
            }
            Picker("Background", selection: choice) {
                ForEach(BackgroundSwatch.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            .pickerStyle(.radioGroup)
        }
    }
}

/// A slider drawn as a ruler: its label and value above, the default marked by a taller
/// tick, and the marker block as the thumb.
private struct RulerSlider: View {
    let inspector: InspectorModel
    let slider: InspectorSlider
    let label: String
    /// How many parts the ruler's ticks divide it into.
    let marks: Int

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool
    /// Falls back to false when the drag ends, also when it is cancelled.
    @GestureState private var isHeld = false

    private static let height = 22.0

    var body: some View {
        let value = inspector.value(of: slider)
        VStack(spacing: Spacing.s2) {
            HStack {
                Text(label).textStyle(Typography.label)
                Spacer()
                if inspector.typing == slider {
                    ValueField(inspector: inspector)
                        .transition(.identity)
                } else {
                    Text(slider.text(value))
                        .textStyle(Self.valueStyle)
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture(count: 2) { inspector.beginTyping(slider) }
                        .transition(.identity)
                }
            }
            .foregroundStyle(Color(isEnabled ? Palette.text : Palette.bench700))
            .frame(height: Typography.label.lineHeight)
            GeometryReader { ruler in
                track(width: ruler.size.width, thumb: slider.fraction(of: value) * ruler.size.width)
                    // Past the ruler's ends as far as the thumb goes, and 32 pt tall.
                    .contentShape(Rectangle().inset(by: -InspectorModel.thumbWidth / 2))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($isHeld) { _, held, _ in held = true }
                            .onChanged { inspector.drag(slider, toX: $0.location.x, width: ruler.size.width) }
                            .onEnded { _ in inspector.endDrag() }
                    )
            }
            .frame(height: Self.height)
            .overlay {
                if isFocused { FocusBox().padding(.horizontal, -InspectorModel.thumbWidth / 2) }
            }
            .focusable(interactions: .activate)
            .focused($isFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { press in
                switch press.key {
                case .home: inspector.jump(slider, toEnd: false)
                case .end: inspector.jump(slider, toEnd: true)
                default:
                    let steps = press.modifiers.contains(.shift) ? 10 : 1
                    let isMore = press.key == .rightArrow || press.key == .upArrow
                    inspector.step(slider, by: isMore ? steps : -steps, isRepeat: press.phase == .repeat)
                }
                return .handled
            }
        }
        .onChange(of: isHeld) { _, held in
            if !held { inspector.endDrag() }
        }
        .accessibilityElement(children: inspector.typing == slider ? .contain : .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(slider.spoken(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: inspector.step(slider, by: 1)
            case .decrement: inspector.step(slider, by: -1)
            @unknown default: break
            }
        }
    }

    private func track(width: Double, thumb: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                for mark in 0..<marks {
                    let x = size.width * Double(mark) / Double(marks)
                    context.fill(
                        Path(CGRect(x: x, y: 4, width: contrast.hairline, height: 14)),
                        with: .color(Color(contrast.edge(Palette.bench600, isEnabled: isEnabled))))
                }
                // Over the ticks: how far the slider goes shows as one line.
                context.fill(
                    Path(CGRect(x: 0, y: 10, width: size.width, height: 2)),
                    with: .color(
                        Color(contrast.edge(isEnabled ? Palette.border : Palette.bench600, isEnabled: isEnabled))))
                let standard = slider.fraction(of: slider.standard) * size.width
                context.fill(
                    Path(CGRect(x: standard, y: 0, width: contrast.hairline, height: size.height)),
                    with: .color(Color(isEnabled ? standardMark : contrast.edge(Palette.bench600, isEnabled: false))))
            }
            if isEnabled {
                Rectangle()
                    .fill(Color(Palette.acetate800))
                    // Taller than the track once that is nearly as light.
                    .frame(width: thumb, height: contrast == .increased ? 4 : 2)
                    .offset(y: contrast == .increased ? 9 : 10)
            }
            // Without its fill as well as its colour when it can't be moved.
            Rectangle()
                .fill(Color(isEnabled ? Palette.marker : Palette.bench100))
                .overlay {
                    if !isEnabled { EdgeBox(color: Palette.bench700) }
                }
                .frame(width: InspectorModel.thumbWidth, height: Self.height)
                .offset(x: thumb - InspectorModel.thumbWidth / 2)
        }
    }

    /// The mark at the slider's standard value stays lighter than the ticks beside it.
    private var standardMark: DesignColor { contrast == .increased ? Palette.acetate600 : Palette.acetate400 }

    static let valueStyle = TypeStyle(family: .mono, size: 12, lineHeight: 18, weight: 600)
}

/// Zoom in on clicks, Off or On, and under it what it found. The line's place is kept
/// while it is off, so nothing moves.
private struct ZoomToggle: View {
    let inspector: InspectorModel

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s3) {
                Text("Zoom in on clicks")
                    .textStyle(Typography.label)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                OffOnToggle(label: "Zoom in on clicks", isOn: inspector.isZoomOn, set: inspector.setZoom)
            }
            .foregroundStyle(Color(inspector.canSetZoom ? Palette.text : Palette.bench700))
            // Without pointer data there is nothing to find, and that is said above.
            if inspector.editor.hasPointerData {
                Text(inspector.zoomLine ?? "")
                    .textStyle(Self.line)
                    .foregroundStyle(Color(Palette.textMuted))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: Self.line.lineHeight, alignment: .top)
                    .accessibilityHidden(inspector.zoomLine == nil)
            }
        }
    }

    private static let line = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 400)
}

/// Off and On side by side, the chosen one filled. One stop for Tab: the arrows move and
/// choose in one press.
private struct OffOnToggle: View {
    let label: String
    let isOn: Bool
    let set: @MainActor (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            side("OFF", isOn: false)
            side("ON", isOn: true)
        }
        .padding(Strokes.hair)
        .overlay {
            EdgeBox()
        }
        .overlay {
            if isFocused { FocusBox() }
        }
        .animation(.linear(duration: Motion.fade), value: isOn)
        .focusable(interactions: .activate)
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            set(press.key == .rightArrow || press.key == .downArrow)
            return .handled
        }
        .accessibilityRepresentation {
            Picker(label, selection: Binding(get: { isOn }, set: { set($0) })) {
                Text("Off").tag(false)
                Text("On").tag(true)
            }
            .pickerStyle(.radioGroup)
        }
    }

    private func side(_ text: String, isOn side: Bool) -> some View {
        let isChosen = isEnabled && side == isOn
        return Text(text)
            .textStyle(Self.style)
            .foregroundStyle(
                Color(isChosen ? Palette.bench100 : isEnabled ? Palette.textMuted : Palette.bench700)
            )
            .frame(width: 44, height: 30)
            .background(Color(Palette.acetate800, opacity: isChosen ? 1 : 0))
            .contentShape(Rectangle())
            .onTapGesture { set(side) }
    }

    private static let style = TypeStyle(family: .mono, size: 11, lineHeight: 14, weight: 600)
}

/// Takes the place of a slider's value while one is typed. Return, or going somewhere else,
/// applies it and the thumb clamps to its new place. Esc drops it.
private struct ValueField: View {
    @Bindable var inspector: InspectorModel
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TextField("Value", text: $inspector.typed)
            .textFieldStyle(.plain)
            .labelsHidden()
            .textStyle(RulerSlider.valueStyle)
            .multilineTextAlignment(.trailing)
            .frame(width: 56)
            .background {
                EdgeBox()
                    .padding(.horizontal, -Spacing.s1)
                    .padding(.vertical, -2)
            }
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onSubmit(apply)
            .onExitCommand { inspector.cancelTyping() }
            .onChange(of: isFocused) { _, focused in
                if !focused { apply() }
            }
    }

    private func apply() {
        withAnimation(reduceMotion ? nil : .clamp()) { inspector.endTyping() }
    }
}

/// The keyboard's box, 2 pt outside a part, or outside the marker box round it.
private struct FocusBox: View {
    var outset = 0.0

    var body: some View {
        Rectangle()
            .strokeBorder(Color(Palette.focus), lineWidth: Strokes.focus)
            .padding(-(outset + Strokes.focusOffset + Strokes.focus))
    }
}

extension Color {
    init(_ swatch: BackgroundSwatch) {
        let color = swatch.color
        self.init(
            .sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
    }
}
