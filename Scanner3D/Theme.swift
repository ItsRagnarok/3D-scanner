import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let ink = Color(hex: 0x17181C)
    static let quiet = Color(hex: 0x5A5C64)
    static let field = Color(hex: 0xF1F1F3)
    static let marker = Color(hex: 0x2457FF)
}

/// The white panel at the bottom of most screens.
struct Panel<Content: View>: View {
    var dark = false
    var spacing: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(dark ? .white : Color.ink)
            .background(UnevenRoundedRectangle(topLeadingRadius: 32, topTrailingRadius: 32).fill(dark ? Color.ink : .white).ignoresSafeArea(edges: .bottom))
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Capsule().fill(enabled ? Color.ink : Color(hex: 0x6E7078)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct SoftButton: ButtonStyle {
    var fill = Color.field
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.callout.weight(.semibold)).foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Capsule().fill(fill))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Segmented choice in the app's own style.
struct Choice<T: Hashable>: View {
    var options: [(T, String)]
    @Binding var value: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { v, name in
                Button { value = v } label: {
                    Text(name).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        .background(RoundedRectangle(cornerRadius: 14).fill(value == v ? .white : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == v ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.field))
    }
}

struct Dot: View {
    var on: Bool
    var body: some View {
        Circle().strokeBorder(on ? Color.ink : Color(hex: 0x8B8D95), lineWidth: on ? 7 : 2).background(Circle().fill(.white)).frame(width: 24, height: 24)
    }
}

enum Format {
    static func length(_ m: Float) -> String {
        if m >= 1 { return decimal(Double(m), 2) + " m" }
        if m >= 0.1 { return decimal(Double(m) * 100, 1) + " cm" }
        return decimal(Double(m) * 1000, 0) + " mm"
    }
    /// Short, for a number that changes all the time.
    static func near(_ m: Float) -> String { m >= 1 ? decimal(Double(m), 1) + " m" : "\(Int((m * 100).rounded())) cm" }
    static func decimal(_ v: Double, _ places: Int) -> String { v.formatted(.number.precision(.fractionLength(places)).locale(Locale(identifier: "ro_RO"))) }
    static func count(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier: "ro_RO"))) }
    static func scale(_ s: Float) -> String { s < 1 ? "1:\(Int((1 / s).rounded()))" : s == s.rounded() ? "\(Int(s)):1" : decimal(Double(s), 1) + ":1" }
}
