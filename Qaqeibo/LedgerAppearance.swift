import SwiftUI

enum LedgerAppearance {
    static let background = Color(red: 0.95, green: 0.97, blue: 1.00)
    static let surface = Color.white
    static let border = Color(red: 0.87, green: 0.91, blue: 0.96)

    static func tint(_ type: TransactionType, in scheme: ColorScheme) -> Color {
        switch (type, scheme) {
        case (.income, .dark): Color(red: 0.20, green: 0.83, blue: 0.60)
        case (.income, _): Color(red: 0.06, green: 0.48, blue: 0.35)
        case (.expense, .dark): Color(red: 0.97, green: 0.44, blue: 0.44)
        case (.expense, _): Color(red: 0.76, green: 0.24, blue: 0.25)
        }
    }

    static func category(_ label: String, in type: TransactionType) -> Color {
        let palette: [Color] = [
            Color(red: 0.32, green: 0.38, blue: 0.79), .teal, .orange, .pink,
            Color(red: 0.32, green: 0.45, blue: 0.57), .purple, .cyan, .gray
        ]
        return palette[type.labels.firstIndex(of: label) ?? 0]
    }
}

struct YenAmount: View {
    let amount: UInt128
    var sign = ""
    var symbolFont: Font = .caption
    var animated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let style = IntegerFormatStyle<UInt128>(locale: Locale(identifier: "ja_JP"))
        let formatted = amount.formatted(style)
        HStack(spacing: 1) {
            Text(sign + "¥")
                .font(symbolFont)
                .foregroundStyle(.secondary)
            Text(formatted)
                .contentTransition(.numericText())
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sign + formatted + "円")
        .animation(animated && !reduceMotion ? .snappy(duration: 0.35) : nil, value: amount)
    }
}

extension View {
    func ledgerCard() -> some View {
        background(LedgerAppearance.surface, in: .rect(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(LedgerAppearance.border)
                    .allowsHitTesting(false)
            }
    }
}
