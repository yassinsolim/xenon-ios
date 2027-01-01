import SwiftUI
import XenonIOS

/// Frame rate, temperature and memory. The player drags it where it is not in the way.
struct PerformanceHUD: View {
    var performance: PlayModel.Performance

    var body: some View {
        HStack(spacing: 12) {
            value(performance.frames.framesPerSecond, "FPS", color: rateColor)
            value(performance.frames.onePercentLow, "1% LOW")
            value(performance.frames.frameMilliseconds, "MS", digits: 1)
            HStack(spacing: 4) {
                Image(systemName: thermal.symbol)
                Text(thermal.title)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(thermal.color)
            value(Double(performance.memoryMB), "MB")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.black.opacity(0.62), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func value(_ value: Double, _ unit: String, digits: Int = 0, color: Color = .white) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value.isFinite ? value : 0, format: .number.precision(.fractionLength(digits)).grouping(.never))
                .font(.system(size: 14, weight: .bold)).monospacedDigit()
                .foregroundStyle(color)
            Text(unit).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
        }
    }

    private var rateColor: Color {
        performance.frames.framesPerSecond >= Double(performance.targetRate) * 0.95 ? Theme.emerald : Theme.warning
    }

    private var thermal: (title: String, symbol: String, color: Color) {
        switch performance.thermalState {
        case .nominal: ("Cool", "thermometer.low", Theme.emerald)
        case .fair: ("Warm", "thermometer.medium", .white)
        case .serious: ("Hot", "thermometer.high", Theme.warning)
        case .critical: ("Too hot", "flame.fill", Theme.danger)
        @unknown default: ("Unknown", "thermometer.medium", .white)
        }
    }
}

/// Lets its content be dragged to any place on the screen. `position` is a part of the screen.
struct Movable<Content: View>: View {
    @Binding var position: CGPoint
    @ViewBuilder var content: Content
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { screen in
            content
                .background(GeometryReader { inner in
                    Color.clear
                        .onAppear { size = inner.size }
                        .onChange(of: inner.size) { size = inner.size }
                })
                .position(place(CGPoint(x: position.x * screen.size.width, y: position.y * screen.size.height),
                                in: screen.size))
                .gesture(DragGesture(coordinateSpace: .named("screen")).onChanged { drag in
                    let point = place(drag.location, in: screen.size)
                    position = CGPoint(x: point.x / max(screen.size.width, 1), y: point.y / max(screen.size.height, 1))
                })
        }
        .coordinateSpace(.named("screen"))
    }

    private func place(_ point: CGPoint, in screen: CGSize) -> CGPoint {
        func inside(_ value: Double, _ half: Double, _ whole: Double) -> Double {
            half * 2 >= whole ? whole / 2 : min(max(value, half), whole - half)
        }
        return CGPoint(x: inside(point.x, size.width / 2, screen.width),
                       y: inside(point.y, size.height / 2, screen.height))
    }
}

struct AchievementToast: View {
    var achievement: Achievement
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Opened at once, without the animation.
    init(achievement: Achievement, isOpen: Bool = false) {
        self.achievement = achievement
        _isOpen = State(initialValue: isOpen)
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "trophy.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Theme.emerald.gradient, in: Circle())
            if isOpen {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Achievement unlocked").font(.subheadline).foregroundStyle(.white.opacity(0.75))
                    HStack(spacing: 8) {
                        GamerscoreLabel(score: Int(achievement.gamerscore))
                        Text(achievement.name).fontWeight(.semibold).lineLimit(1)
                    }
                }
                .foregroundStyle(.white)
                .padding(.trailing, 26)
                .transition(.opacity)
            }
        }
        .padding(6)
        .background(Color(white: 0.11).opacity(0.96), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line))
        .frame(maxWidth: 460)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.25).delay(0.25)) { isOpen = true }
        }
        .accessibilityElement(children: .combine)
    }
}

/// How a touch control looks.
struct TouchGlyph: View {
    var control: TouchControl
    var isPressed = false
    /// Where the stick is, from -1 to 1.
    var stick = SIMD2<Float>.zero

    var body: some View {
        GeometryReader { area in
            let side = min(area.size.width, area.size.height)
            ZStack {
                Circle().fill(isPressed ? tint.opacity(0.45) : .black.opacity(0.3))
                Circle().strokeBorder(tint.opacity(isPressed ? 1 : 0.75), lineWidth: max(side * 0.025, 1.5))
                switch control {
                case .leftStick, .rightStick:
                    Circle().fill(.white.opacity(0.75)).frame(width: side * 0.44)
                        .offset(x: Double(stick.x) * side * 0.28, y: -Double(stick.y) * side * 0.28)
                case .dpad:
                    Image(systemName: "dpad.fill").resizable().scaledToFit().frame(width: side * 0.62)
                        .foregroundStyle(.white.opacity(0.85))
                case .back:
                    Image(systemName: "chevron.left").font(.system(size: side * 0.42, weight: .bold))
                case .start:
                    Image(systemName: "chevron.right").font(.system(size: side * 0.42, weight: .bold))
                default:
                    Text(label).font(.system(size: side * 0.38, weight: .bold, design: .rounded))
                }
            }
            .foregroundStyle(tint)
            .frame(width: area.size.width, height: area.size.height)
        }
        .accessibilityLabel(control.title)
    }

    private var label: String {
        switch control {
        case .a: "A"
        case .b: "B"
        case .x: "X"
        case .y: "Y"
        case .leftTrigger: "LT"
        case .rightTrigger: "RT"
        case .leftShoulder: "LB"
        case .rightShoulder: "RB"
        case .leftThumb: "LS"
        case .rightThumb: "RS"
        default: ""
        }
    }

    private var tint: Color {
        switch control {
        case .a: Color(red: 0.45, green: 0.85, blue: 0.4)
        case .b: Color(red: 0.95, green: 0.4, blue: 0.36)
        case .x: Color(red: 0.4, green: 0.65, blue: 1)
        case .y: Color(red: 1, green: 0.82, blue: 0.3)
        default: .white
        }
    }
}

extension TouchControl {
    var title: String {
        switch self {
        case .leftStick: "Left stick"
        case .rightStick: "Right stick"
        case .dpad: "D-pad"
        case .a: "A"
        case .b: "B"
        case .x: "X"
        case .y: "Y"
        case .leftTrigger: "Left trigger"
        case .rightTrigger: "Right trigger"
        case .leftShoulder: "Left bumper"
        case .rightShoulder: "Right bumper"
        case .leftThumb: "Left stick click"
        case .rightThumb: "Right stick click"
        case .back: "Back"
        case .start: "Start"
        }
    }

    func isPressed(in pad: GamepadSnapshot) -> Bool {
        switch self {
        case .leftStick: return pad.leftStick != .zero
        case .rightStick: return pad.rightStick != .zero
        case .leftTrigger: return pad.leftTrigger > 0
        case .rightTrigger: return pad.rightTrigger > 0
        case .dpad: return pad.buttons & 0xF != 0
        default: return pad.buttons & button != 0
        }
    }
}

/// The controls of a layout, without reacting to touches.
struct TouchControls: View {
    var layout: TouchLayout
    var pad = GamepadSnapshot()

    var body: some View {
        GeometryReader { screen in
            ForEach(TouchControl.allCases) { control in
                if let frame = layout.frame(of: control, in: screen.size) {
                    TouchGlyph(control: control, isPressed: control.isPressed(in: pad),
                               stick: control == .leftStick ? pad.leftStick : control == .rightStick ? pad.rightStick : .zero)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .opacity(layout.opacity)
        .allowsHitTesting(false)
    }
}

#if os(iOS)
/// The controls and the fingers on them.
struct TouchOverlay: View {
    var layout: TouchLayout
    /// Hidden controls still work, and the first touch brings them back.
    var isVisible: Bool
    var onChange: (GamepadSnapshot) -> Void
    @State private var pad = GamepadSnapshot()

    var body: some View {
        ZStack {
            TouchControls(layout: layout, pad: pad).opacity(isVisible ? 1 : 0)
            TouchSurface(layout: layout) {
                pad = $0
                onChange($0)
            }
        }
    }
}

/// SwiftUI gives a gesture to one view at a time; this takes every finger on the screen.
private struct TouchSurface: UIViewRepresentable {
    var layout: TouchLayout
    var onChange: (GamepadSnapshot) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.onChange = onChange
        if view.layout != layout {
            view.layout = layout
            view.release()
        }
    }

    final class Surface: UIView {
        var layout = TouchLayout.standard
        var onChange: ((GamepadSnapshot) -> Void)?
        private var tracker = TouchTracker<ObjectIdentifier>()
        private var last = GamepadSnapshot()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        /// Touches next to the controls go to what is below.
        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            TouchTracker<ObjectIdentifier>.control(at: point, layout: layout, screen: bounds.size) != nil
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                tracker.began(ObjectIdentifier(touch), at: touch.location(in: self), layout: layout, screen: bounds.size)
            }
            report()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches {
                tracker.moved(ObjectIdentifier(touch), to: touch.location(in: self), layout: layout, screen: bounds.size)
            }
            report()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            touches.forEach { tracker.ended(ObjectIdentifier($0)) }
            report()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesEnded(touches, with: event)
        }

        func release() {
            tracker.endAll()
            report()
        }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            if window == nil {
                release()
            }
        }

        private func report() {
            let pad = tracker.gamepad(layout: layout, screen: bounds.size)
            guard pad != last else { return }
            last = pad
            // Not in the middle of a view update, which is when release() may be called.
            DispatchQueue.main.async { [onChange] in onChange?(pad) }
        }
    }
}
#endif

/// Moves and resizes the touch controls: drag one, or pinch it.
struct TouchLayoutEditor: View {
    @Binding var layout: TouchLayout
    var close: () -> Void
    @State private var selected: TouchControl?
    @State private var sizeBefore: Double?

    var body: some View {
        GeometryReader { screen in
            ZStack {
                Color.black.opacity(0.72).ignoresSafeArea().onTapGesture { selected = nil }
                ForEach(TouchControl.allCases) { control in
                    if let frame = layout.frame(of: control, in: screen.size) {
                        TouchGlyph(control: control, isPressed: control == selected)
                            .overlay(Circle().stroke(Theme.emerald, lineWidth: control == selected ? 3 : 0))
                            .contentShape(Circle())
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                            .gesture(drag(control, screen.size).simultaneously(with: pinch(control, screen.size)))
                    }
                }
                panel(screen.size).position(x: screen.size.width / 2, y: screen.size.height * 0.36)
            }
            .coordinateSpace(.named("editor"))
        }
    }

    private func drag(_ control: TouchControl, _ screen: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("editor")).onChanged { drag in
            selected = control
            if drag.translation != .zero {
                layout.move(control, to: drag.location, in: screen)
            }
        }
    }

    private func pinch(_ control: TouchControl, _ screen: CGSize) -> some Gesture {
        MagnifyGesture().onChanged { pinch in
            let before = sizeBefore ?? layout.placements[control]?.size ?? 0.15
            sizeBefore = before
            layout.resize(control, to: before * pinch.magnification, in: screen)
        }
        .onEnded { _ in sizeBefore = nil }
    }

    private func panel(_ screen: CGSize) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(TouchPreset.allCases) { preset in
                    Button(preset.title) {
                        layout.placements = preset.layout.placements
                        selected = nil
                    }
                    .buttonStyle(.bordered)
                }
                Button("Done", action: close).buttonStyle(.borderedProminent)
            }
            LabeledContent("Opacity") { Slider(value: $layout.opacity, in: 0.15...1) }
            if let control = selected, let size = layout.placements[control]?.size {
                LabeledContent(control.title) {
                    Slider(value: Binding { size } set: { layout.resize(control, to: $0, in: screen) },
                           in: TouchPlacement.sizes)
                }
            } else {
                Text("Drag a control to move it. Pinch it, or select it, to change its size.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .padding(12)
        .frame(width: 400)
        .card()
        .tint(Theme.emerald)
    }
}
