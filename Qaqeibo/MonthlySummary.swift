import Foundation

struct MonthlySummary {
    struct LabelTotal: Identifiable {
        let label: String
        let amount: UInt128
        let share: Double

        var id: String { label }
    }

    let total: UInt128
    let labels: [LabelTotal]

    // The caller supplies one month's transactions for this type.
    init(type: TransactionType, transactions: [Transaction]) {
        var totalsByLabel: [String: UInt128] = [:]
        var total: UInt128 = 0
        for transaction in transactions {
            let amount = UInt128(transaction.amount)
            totalsByLabel[transaction.label, default: 0] += amount
            total += amount
        }

        self.total = total
        labels = type.labels.compactMap { label in
            guard let amount = totalsByLabel[label] else { return nil }
            return LabelTotal(label: label, amount: amount, share: Double(amount) / Double(total))
        }
    }
}
