import Charts
import SwiftUI

struct MonthlyStatisticsView: View {
    let income: MonthlySummary
    let expenses: MonthlySummary
    @Binding var type: TransactionType
    @Binding var selectedLabel: String?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredLabel: String?

    private var summary: MonthlySummary { type == .income ? income : expenses }
    private var labels: [MonthlySummary.LabelTotal] {
        summary.labels.sorted { $0.amount > $1.amount }
    }
    private var highlight: String? { hoveredLabel ?? selectedLabel }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("月別サマリー").font(.headline)
                    HStack(spacing: 10) {
                        totalCard(.income, total: income.total)
                        totalCard(.expense, total: expenses.total)
                    }
                    balance
                    breakdown
                }
                .padding(18)
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: type) { hoveredLabel = nil }
        .onChange(of: summary.labels.map(\.amount)) { hoveredLabel = nil }
    }

    private var breakdown: some View {
        VStack(spacing: 14) {
            Picker("内訳", selection: $type) {
                Text("支出内訳").tag(TransactionType.expense)
                Text("収入内訳").tag(TransactionType.income)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            donut
                .padding(.vertical, labels.isEmpty ? 6 : 0)

            if labels.isEmpty {
                Divider()
                VStack(spacing: 4) {
                    Text("この月の\(type.title)はまだありません")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("「取引を追加」から記録や取り込みを行えます。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)

                Spacer(minLength: 0)
            } else {
                ForEach(labels) { row in
                    breakdownRow(row)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ledgerCard()
    }

    private func totalCard(_ type: TransactionType, total: UInt128) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(type.title + "合計", systemImage: type == .income ? "arrow.down.left" : "arrow.up.right")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            YenAmount(amount: total, symbolFont: .subheadline, animated: true)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .foregroundStyle(LedgerAppearance.tint(type, in: scheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .ledgerCard()
    }

    private var balance: some View {
        let isPositive = income.total > expenses.total
        let isNegative = income.total < expenses.total
        return HStack {
            Text("収支差額").foregroundStyle(.secondary)
            Spacer()
            YenAmount(amount: isNegative ? expenses.total - income.total : income.total - expenses.total,
                      sign: isNegative ? "−" : isPositive ? "+" : "", animated: true)
                .font(.body.weight(.semibold))
        }
        .padding(.horizontal, 4)
    }

    private var donut: some View {
        let diameter: CGFloat = 192
        return ZStack {
            if labels.isEmpty {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.15), lineWidth: diameter * 0.19)
                    .frame(width: diameter, height: diameter)
            } else {
                Chart(labels) { row in
                    SectorMark(
                        angle: .value("構成比", row.share),
                        innerRadius: .ratio(0.62),
                        angularInset: labels.count == 1 ? 0 : 2
                    )
                    .cornerRadius(4)
                    .foregroundStyle(LedgerAppearance.category(row.label, in: type))
                    .opacity(highlight == nil || highlight == row.label ? 1 : 0.26)
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Color.clear.contentShape(.rect)
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let position):
                                    if let frame = proxy.plotFrame {
                                        hoveredLabel = label(at: position, in: geometry[frame])
                                    }
                                case .ended: hoveredLabel = nil
                                }
                            }
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: labels.map(\.amount))
                .accessibilityHidden(true)
            }

            VStack(spacing: 4) {
                if let row = labels.first(where: { $0.label == highlight }) {
                    Text(row.label).font(.caption).foregroundStyle(.secondary)
                    YenAmount(amount: row.amount)
                        .font(.system(.headline, design: .rounded))
                    Text(row.share.formatted(.percent.precision(.fractionLength(1))))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if labels.isEmpty {
                    Text("データがありません")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text(type == .income ? "総収入" : "総支出").font(.caption).foregroundStyle(.secondary)
                    YenAmount(amount: summary.total)
                        .font(.system(.headline, design: .rounded))
                }
            }
            .frame(width: diameter * 0.56)
            .allowsHitTesting(false)
        }
        .frame(width: diameter, height: diameter)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private func breakdownRow(_ row: MonthlySummary.LabelTotal) -> some View {
        Button {
            selectedLabel = selectedLabel == row.label ? nil : row.label
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(LedgerAppearance.category(row.label, in: type))
                        .frame(width: 8, height: 8)
                    Text(row.label).lineLimit(1)
                    if row.label == TransactionType.unclassifiedLabel {
                        Text("\(row.count)件")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(row.share.formatted(.percent.precision(.fractionLength(1))))
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.quaternary, in: .capsule)
                    YenAmount(amount: row.amount)
                        .frame(minWidth: 86, alignment: .trailing)
                }
                GeometryReader { geometry in
                    Capsule().fill(LedgerAppearance.category(row.label, in: type))
                        .frame(width: geometry.size.width * row.share)
                }
                .frame(height: 3)
                .background(Color.secondary.opacity(0.1), in: .capsule)
                .accessibilityHidden(true)
            }
            .padding(5)
            .background(highlight == row.label ? Color.accentColor.opacity(0.12) : .clear,
                        in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hoveredLabel = $0 ? row.label : nil }
        .accessibilityAddTraits(selectedLabel == row.label ? .isSelected : [])
        .help("取引一覧をこのラベルで絞り込む")
    }

    private func label(at position: CGPoint, in frame: CGRect) -> String? {
        let x = position.x - frame.midX
        let y = position.y - frame.midY
        let radius = min(frame.width, frame.height) / 2
        guard (radius * 0.62...radius).contains(hypot(x, y)) else { return nil }
        let fraction = (atan2(x, -y) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
        var end = 0.0
        for row in labels {
            end += row.share
            if fraction < end { return row.label }
        }
        return labels.last?.label
    }
}
