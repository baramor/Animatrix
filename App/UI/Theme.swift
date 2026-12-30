import SwiftUI

/// Charcoal studio with one accent: the pale blue of an animator's non-photo pencil.
enum Theme {
    static let backdrop = Color(red: 0.075, green: 0.078, blue: 0.086)
    static let bar = Color(red: 0.118, green: 0.122, blue: 0.133)
    static let panel = Color(red: 0.145, green: 0.150, blue: 0.163)
    static let raised = Color(red: 0.205, green: 0.212, blue: 0.230)
    static let line = Color.white.opacity(0.08)
    static let text = Color(white: 0.93)
    static let dim = Color(white: 0.62)
    static let accent = Color(red: 0.49, green: 0.77, blue: 0.93)
    static let onAccent = Color(red: 0.06, green: 0.12, blue: 0.16)
    static let playhead = Color(red: 0.93, green: 0.36, blue: 0.30)

    /// Layer label colors; index 0 means none.
    static let labels: [Color] = [Color(white: 0.42), Color(red: 0.80, green: 0.36, blue: 0.32), Color(red: 0.84, green: 0.57, blue: 0.27),
                                  Color(red: 0.80, green: 0.72, blue: 0.32), Color(red: 0.42, green: 0.67, blue: 0.42),
                                  Color(red: 0.33, green: 0.62, blue: 0.74), Color(red: 0.58, green: 0.47, blue: 0.77)]
    static let labelNames = ["None", "Red", "Orange", "Yellow", "Green", "Blue", "Purple"]
}

extension Color {
    init(_ c: RGBA) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) }
}

struct IconButton: View {
    let title: String
    let symbol: String
    var isOn = false
    var size: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
                .frame(width: size, height: size)
                .background(isOn ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(title)
    }
}

struct PressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.3)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    /// Spreads out the low end, for sizes.
    var curved = false
    var format: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
    var onEnd: () -> Void = {}

    private var position: Binding<Double> {
        Binding {
            let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            return curved ? pow(max(0, t), 1 / 2.5) : t
        } set: {
            value = range.lowerBound + (curved ? pow($0, 2.5) : $0) * (range.upperBound - range.lowerBound)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).foregroundStyle(Theme.dim)
                Spacer()
                Text(format(value)).monospacedDigit().foregroundStyle(Theme.text)
            }
            .font(.footnote)
            Slider(value: position) { editing in if !editing { onEnd() } }
                .tint(Theme.accent)
                .accessibilityLabel(title)
                .accessibilityValue(format(value))
        }
    }
}
