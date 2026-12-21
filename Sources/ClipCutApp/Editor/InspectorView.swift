import ClipCutDesign
import SwiftUI

/// The inspector: the background, the frame around the recording, and the cursor. It
/// never scrolls: its sections fit the smallest window.
struct InspectorView: View {
    let inspector: InspectorModel

    static let margin = Spacing.s6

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
                RulerSlider(inspector: inspector, slider: .cursorSize, label: "Size", marks: 8)
                    .disabled(!inspector.isEnabled(.cursorSize))
            }
        }
        .padding(Self.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(Palette.bench100))
        // Edits are held while an MP4 saves, so a value half typed is left.
        .onChange(of: inspector.editor.takesEdits) { _, takesEdits in
            if !takesEdits { inspector.endTyping() }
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
                    .overlay {
                        Rectangle().strokeBorder(Color(Palette.border), lineWidth: Strokes.hair)
                    }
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
                    ValueField(inspector: inspector, start: InspectorSlider.number(value))
                        .transition(.identity)
                } else {
                    Text(slider.text(value))
                        .textStyle(Self.valueStyle)
                        .contentShape(Rectangle().inset(by: -3))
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
                        Path(CGRect(x: x, y: 4, width: 1, height: 14)), with: .color(Color(Palette.bench600)))
                }
                // Over the ticks: how far the slider goes shows as one line.
                context.fill(
                    Path(CGRect(x: 0, y: 10, width: size.width, height: 2)),
                    with: .color(Color(isEnabled ? Palette.border : Palette.bench600)))
                let standard = slider.fraction(of: slider.standard) * size.width
                context.fill(
                    Path(CGRect(x: standard, y: 0, width: 1, height: size.height)),
                    with: .color(Color(isEnabled ? Palette.acetate400 : Palette.bench600)))
            }
            if isEnabled {
                Rectangle()
                    .fill(Color(Palette.acetate800))
                    .frame(width: thumb, height: 2)
                    .offset(y: 10)
            }
            // Without its fill as well as its colour when it can't be moved.
            Rectangle()
                .fill(Color(isEnabled ? Palette.marker : Palette.bench100))
                .overlay {
                    if !isEnabled {
                        Rectangle().strokeBorder(Color(Palette.bench700), lineWidth: Strokes.hair)
                    }
                }
                .frame(width: InspectorModel.thumbWidth, height: Self.height)
                .offset(x: thumb - InspectorModel.thumbWidth / 2)
        }
    }

    static let valueStyle = TypeStyle(family: .mono, size: 12, lineHeight: 18, weight: 600)
}

/// Takes the place of a slider's value while one is typed. Return applies it and the thumb
/// clamps to its new place; Esc, or a click somewhere else, leaves it.
private struct ValueField: View {
    let inspector: InspectorModel
    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(inspector: InspectorModel, start: String) {
        self.inspector = inspector
        _text = State(initialValue: start)
    }

    var body: some View {
        TextField("Value", text: $text)
            .textFieldStyle(.plain)
            .labelsHidden()
            .textStyle(RulerSlider.valueStyle)
            .multilineTextAlignment(.trailing)
            .frame(width: 56)
            .background {
                Rectangle()
                    .strokeBorder(Color(Palette.border), lineWidth: Strokes.hair)
                    .padding(.horizontal, -Spacing.s1)
                    .padding(.vertical, -2)
            }
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onSubmit {
                withAnimation(reduceMotion ? nil : .clamp()) { inspector.endTyping(text) }
            }
            .onExitCommand { inspector.endTyping() }
            .onChange(of: isFocused) { _, focused in
                if !focused { inspector.endTyping() }
            }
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
