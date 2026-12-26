import SwiftUI
import AppKit

/// One set of measurements shared by the curve, the handles, the labels and the drag areas.
enum EQGeometry {
    static let height: CGFloat = 156          // +12 dB to -12 dB
    static let handle: CGFloat = 13
    static let margin: CGFloat = 7            // room for the handle at both ends

    static func x(_ index: Int, width: CGFloat) -> CGFloat { (CGFloat(index) + 0.5) * width / 10 }
    static func y(_ gain: Float) -> CGFloat { height * CGFloat(12 - min(12, max(-12, gain))) / 24 }
    static func gain(atY y: CGFloat) -> Float { snap(12 - Float(y / height) * 24) }
    static func snap(_ gain: Float) -> Float { (min(12, max(-12, gain)) * 2).rounded() / 2 }

    static func text(_ gain: Float) -> String {
        let value = (gain * 2).rounded() / 2
        if value == 0 { return "0" }
        let body = value == value.rounded() ? String(format: "%.0f", abs(value)) : String(format: "%.1f", abs(value))
        return (value > 0 ? "+" : "−") + body
    }

    static func line(_ gains: [Float], width: CGFloat) -> Path {
        var path = Path()
        guard gains.count == 10 else { return path }
        path.move(to: CGPoint(x: x(0, width: width), y: y(gains[0])))
        for i in 1..<10 {
            let start = CGPoint(x: x(i - 1, width: width), y: y(gains[i - 1]))
            let end = CGPoint(x: x(i, width: width), y: y(gains[i]))
            let mid = (start.x + end.x) / 2
            path.addCurve(to: end, control1: CGPoint(x: mid, y: start.y), control2: CGPoint(x: mid, y: end.y))
        }
        return path
    }

    static func area(_ gains: [Float], width: CGFloat) -> Path {
        var path = line(gains, width: width)
        guard gains.count == 10 else { return path }
        path.addLine(to: CGPoint(x: x(9, width: width), y: height))
        path.addLine(to: CGPoint(x: x(0, width: width), y: height))
        path.closeSubpath()
        return path
    }
}

struct EQPlotView: View {
    let gains: [Float]                 // what you hear (the sliders)
    let assigned: [Float]?             // curve chosen for the track; nil when unknown
    let curveName: String
    let enabled: Bool
    let change: (Int, Float) -> Void

    @Environment(\.colorScheme) private var scheme

    private static let bandNames = ["32 Hz", "64 Hz", "125 Hz", "250 Hz", "500 Hz",
                                    "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"]

    private var differs: Bool {
        guard let assigned, assigned.count == gains.count else { return false }
        return zip(assigned, gains).contains { abs($0 - $1) >= 0.05 }
    }

    var body: some View {
        let palette = FlowPalette(scheme)
        VStack(spacing: 0) {
            numbers(palette)
            plot(palette)
                .padding(.top, 9 - EQGeometry.margin)
            labels
                .padding(.top, 10 - EQGeometry.margin)
            legend(palette)
                .padding(.top, 14)
        }
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
    }

    private func numbers(_ palette: FlowPalette) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<gains.count, id: \.self) { i in
                Text(EQGeometry.text(gains[i]))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundColor((gains[i] * 2).rounded() == 0 ? .secondary : palette.accent)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private var labels: some View {
        HStack(spacing: 0) {
            ForEach(0..<10, id: \.self) { i in
                Text(EQModel.frequencyLabels[i])
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityHidden(true)
    }

    private func plot(_ palette: FlowPalette) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                drawing(width: width, palette: palette)
                    .frame(width: width, height: EQGeometry.height)
                    .offset(y: EQGeometry.margin)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                HStack(spacing: 0) {
                    ForEach(0..<gains.count, id: \.self) { i in
                        BandControl(value: gains[i], name: Self.bandNames[i], enabled: enabled) { change(i, $0) }
                    }
                }
            }
        }
        .frame(height: EQGeometry.height + 2 * EQGeometry.margin)
    }

    private func drawing(width: CGFloat, palette: FlowPalette) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<gains.count, id: \.self) { i in
                let x = EQGeometry.x(i, width: width)
                let top = min(EQGeometry.y(gains[i]), EQGeometry.y(0))
                Rectangle()
                    .fill(palette.divider)
                    .frame(width: 1, height: EQGeometry.height)
                    .position(x: x, y: EQGeometry.height / 2)
                Rectangle()
                    .fill(palette.accent.opacity(0.35))
                    .frame(width: 2, height: abs(EQGeometry.y(gains[i]) - EQGeometry.y(0)))
                    .position(x: x, y: top + abs(EQGeometry.y(gains[i]) - EQGeometry.y(0)) / 2)
            }

            Path { path in
                path.move(to: CGPoint(x: EQGeometry.x(0, width: width), y: EQGeometry.y(0)))
                path.addLine(to: CGPoint(x: EQGeometry.x(9, width: width), y: EQGeometry.y(0)))
            }
            .stroke(Color.secondary.opacity(0.38), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))

            EQGeometry.area(gains, width: width)
                .fill(LinearGradient(colors: [palette.accent.opacity(0.25), palette.accent.opacity(0)],
                                     startPoint: .top, endPoint: .bottom))

            if differs, let assigned {
                EQGeometry.line(assigned, width: width)
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.3, dash: [4, 4]))
            }

            EQGeometry.line(gains, width: width)
                .stroke(palette.accent, style: StrokeStyle(lineWidth: 2.15, lineCap: .round))

            ForEach(0..<gains.count, id: \.self) { i in
                Circle()
                    .fill(Color.white)
                    .frame(width: EQGeometry.handle, height: EQGeometry.handle)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .position(x: EQGeometry.x(i, width: width), y: EQGeometry.y(gains[i]))
            }
        }
    }

    private func legend(_ palette: FlowPalette) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Capsule().fill(palette.accent).frame(width: 15, height: 2)
                Text(differs ? "Applied EQ" : "\(curveName) curve")
                    .lineLimit(1)
            }
            if differs {
                HStack(spacing: 5) {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 0.5))
                        path.addLine(to: CGPoint(x: 15, y: 0.5))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .frame(width: 15, height: 1)
                    Text("Assigned curve")
                }
            }
            Spacer()
            Text("±12 dB")
        }
        .font(.system(size: 10.5))
        .foregroundColor(.secondary)
    }
}

/// The invisible drag and keyboard area for one band.
struct BandControl: NSViewRepresentable {
    let value: Float
    let name: String
    let enabled: Bool
    let change: (Float) -> Void

    func makeNSView(context: Context) -> BandNSView { BandNSView() }

    func updateNSView(_ view: BandNSView, context: Context) {
        view.name = name
        view.enabled = enabled
        view.change = change
        view.toolTip = "\(name) · \(EQGeometry.text(value)) dB"
        if view.value != value {
            view.value = value
            view.noteFocusRingMaskChanged()
        }
    }
}

final class BandNSView: NSView {
    var value: Float = 0
    var name = ""
    var enabled = true
    var change: (Float) -> Void = { _ in }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { enabled }
    override var canBecomeKeyView: Bool { enabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var handleRect: NSRect {
        let size = EQGeometry.handle
        return NSRect(x: bounds.midX - size / 2,
                      y: EQGeometry.margin + EQGeometry.y(value) - size / 2,
                      width: size, height: size)
    }
    override var focusRingMaskBounds: NSRect { handleRect }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: handleRect).fill() }

    override func resetCursorRects() {
        if enabled { addCursorRect(bounds, cursor: .resizeUpDown) }
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { change(0) } else { drag(event) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled else { return }
        drag(event)
    }

    private func drag(_ event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y - EQGeometry.margin
        let gain = EQGeometry.gain(atY: y)
        if gain != value { change(gain) }
    }

    override func keyDown(with event: NSEvent) {
        guard enabled else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 126: change(EQGeometry.snap(value + 0.5))   // up
        case 125: change(EQGeometry.snap(value - 0.5))   // down
        case 115: change(12)                             // home
        case 119: change(-12)                            // end
        default: super.keyDown(with: event)
        }
    }

    // MARK: VoiceOver
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { name }
    override func accessibilityValue() -> Any? { "\(EQGeometry.text(value)) dB" }
    override func isAccessibilityEnabled() -> Bool { enabled }
    override func accessibilityPerformIncrement() -> Bool {
        guard enabled else { return false }
        change(EQGeometry.snap(value + 0.5))
        return true
    }
    override func accessibilityPerformDecrement() -> Bool {
        guard enabled else { return false }
        change(EQGeometry.snap(value - 0.5))
        return true
    }
}
