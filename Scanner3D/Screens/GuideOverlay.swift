import SwiftUI
import ScanCore

extension DistanceGuide.Reading {
    /// Colours that also differ in lightness from each other.
    func color(_ perfect: Color) -> Color { zone == .perfect ? perfect : zone == .near ? Color(hex: 0xFF7A4D) : Color(hex: 0x6FA8FF) }

    /// "Depărtează-te 9 cm". Rounded the way a person would say it.
    var advice: String {
        guard zone != .perfect else { return "Distanță perfectă" }
        let step: Float = distance < 0.7 ? 0.01 : distance < 1.7 ? 0.05 : 0.1, m = max(step, (move / step).rounded() * step)
        return (zone == .near ? "Depărtează-te " : "Apropie-te ") + (m >= 0.995 ? Format.decimal(Double(m), 1) + " m" : "\(Int((m * 100).rounded())) cm")
    }
}

extension Reach {
    var text: String {
        func n(_ v: Float) -> String { v == v.rounded() ? "\(Int(v))" : Format.decimal(Double(v), 1) }
        return to < 1 ? "\(Int((from * 100).rounded()))–\(Int((to * 100).rounded())) cm" : "\(n(from))–\(n(to)) m"
    }
}

/// Two rings that meet when the distance is right, a scale with the good zone, and a coloured edge when it is not.
struct GuideOverlay: View {
    let reading: DistanceGuide.Reading
    let reach: Reach
    let color: Color
    @State private var settled = false

    private var perfect: Bool { reading.zone == .perfect }
    private var tint: Color { reading.color(color) }
    private var radius: CGFloat {
        switch reading.zone {
        case .perfect: 62
        case .near: 74 + 34 * CGFloat(reading.strength)
        case .far: 50 - 26 * CGFloat(reading.strength)
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 55).strokeBorder(perfect ? .clear : tint, lineWidth: 7).ignoresSafeArea()
            rings.opacity(perfect && settled ? 0 : 1).offset(y: -40)
            HStack { Spacer(); scale }.padding(.trailing, 16).offset(y: -20)
        }
        .animation(.easeOut(duration: 0.18), value: reading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore).accessibilityLabel(reading.advice)
        // Once it is right, get out of the way of the subject.
        .task(id: perfect) {
            settled = false
            guard perfect, (try? await Task.sleep(for: .seconds(1.1))) != nil else { return }
            withAnimation(.easeOut(duration: 0.4)) { settled = true }
        }
    }

    private var rings: some View {
        ZStack {
            Circle().stroke(Color.ink.opacity(0.55), lineWidth: 9).frame(width: 124, height: 124)
            Circle().stroke(.white, style: StrokeStyle(lineWidth: 3, dash: perfect ? [] : [6, 7])).frame(width: 124, height: 124)
            Circle().stroke(Color.ink.opacity(0.55), lineWidth: perfect ? 13 : 10).frame(width: radius * 2, height: radius * 2)
            Circle().stroke(tint, lineWidth: perfect ? 9 : 6).frame(width: radius * 2, height: radius * 2)
            Image(systemName: perfect ? "checkmark" : reading.zone == .near ? "arrow.down" : "arrow.up").font(.system(size: 34, weight: .bold)).foregroundStyle(perfect ? .white : tint)
        }
    }

    private var scale: some View {
        let h: CGFloat = 270, span = reach.farthest - reach.nearest
        func y(_ m: Float) -> CGFloat { h * (1 - CGFloat((m - reach.nearest) / span)) }
        let mark = h * (1 - CGFloat(reading.place))
        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x4A4C55)).frame(width: 12, height: h).padding(.trailing, 17)
            RoundedRectangle(cornerRadius: 6).fill(color).frame(width: 12, height: y(reach.from) - y(reach.to)).padding(.trailing, 17).offset(y: y(reach.to))
            RoundedRectangle(cornerRadius: 4).fill(.white).frame(width: 28, height: 8).padding(.trailing, 9).offset(y: mark - 4)
            Text(Format.near(reading.distance)).font(.subheadline.bold()).monospacedDigit().contentTransition(.identity).foregroundStyle(Color.ink).padding(.horizontal, 12).frame(height: 30).background(Capsule().fill(tint)).padding(.trailing, 54).offset(y: mark - 15)
        }
        .padding(.vertical, 16)
        .background(alignment: .trailing) { RoundedRectangle(cornerRadius: 23).fill(Color.ink).frame(width: 46) }
    }
}
