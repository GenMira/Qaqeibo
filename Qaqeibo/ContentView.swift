import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let ledger: LedgerStore

    @State private var editor: TransactionEditor.Context?
    @State private var pendingDeletion: Transaction?
    @State private var errorMessage = ""
    @State private var showingError = false
    @State private var saveFailure: UUID?
    @State private var showingMonthPicker = false
    @State private var showingStatistics = false
    @State private var statisticsType = TransactionType.expense
    @State private var listType: TransactionType?
    @State private var listLabel: String?
    @State private var csvError: CSVError?
    @State private var showingCSVExport = false
    @State private var showingAutoLabelRules = false
    @State private var importMessage: String?
    @State private var externalSource: ExternalImportView.Source?

    var body: some View {
        Group {
            if ledger.folder != nil {
                monthlyContent
            } else {
                onboarding
            }
        }
        .background(LedgerAppearance.background.ignoresSafeArea())
        .saveFailureNotice($saveFailure)
        .sheet(item: $editor) { context in
            TransactionEditor(context: context, ledger: ledger)
        }
        .sheet(item: $externalSource) { source in
            ExternalImportView(source: source, ledger: ledger)
        }
        .sheet(isPresented: $showingCSVExport) {
            CSVExportView(ledger: ledger)
        }
        .sheet(isPresented: $showingAutoLabelRules) {
            AutoLabelRulesView(ledger: ledger)
        }
        .sheet(item: $csvError) { error in
            CSVValidationView(error: error)
        }
        .alert("CSV取り込み完了", isPresented: Binding(
            get: { importMessage != nil },
            set: { if !$0 { importMessage = nil } }
        ), presenting: importMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert("取引を削除しますか？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { transaction in
            Button("削除", role: .destructive) { delete(transaction) }
            Button("キャンセル", role: .cancel) {}
        } message: { transaction in
            Text("\(transaction.date.iso8601)の「\(transaction.memo)」を削除します。")
        }
        .alert("操作できませんでした", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var onboarding: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.pie.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 72, height: 72)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 18))
                .accessibilityHidden(true)
            Text("Qaqeibo").font(.largeTitle.weight(.semibold))
            Text(ledger.loadError ?? "収入と支出を記録し、月ごとの家計を振り返れます。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text(ledger.loadError == nil
                 ? "データはMac内の「書類/Qaqeibo」にCSVで保存されます。"
                 : "保存フォルダを再選択するか、アクセスを復旧してから再読み込みしてください。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button(ledger.loadError == nil ? "保存先フォルダを選択する…" : "フォルダを再選択…", action: chooseFolder)
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)
            if ledger.loadError != nil {
                Button("再読み込み", action: ledger.restoreFolder)
            }
        }
        .padding(28)
        .frame(maxWidth: 420)
        .ledgerCard()
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var monthlyContent: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 760 {
                HSplitView {
                    statisticsPane.frame(minWidth: 300, idealWidth: 360, maxWidth: 450, maxHeight: .infinity)
                    transactionsPane.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            } else {
                VStack(spacing: 0) {
                    Picker("表示", selection: $showingStatistics) {
                        Text("取引一覧").tag(false)
                        Text("月別サマリー").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .padding(10)
                    if showingStatistics { statisticsPane } else { transactionsPane }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                monthNavigation
            }
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Button("CSVを書き出す…", systemImage: "square.and.arrow.up") { showingCSVExport = true }
                    .help("CSVを書き出す")
            }
            ToolbarItem(placement: .secondaryAction) {
                Menu("設定", systemImage: "gearshape") {
                    Button("自動ラベル設定…") { showingAutoLabelRules = true }
                    Button("台帳を再読み込み", action: reloadLedger)
                    Button("保存フォルダを変更…", action: chooseFolder)
                }
            }
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("手動入力") { edit(nil) }
                        .keyboardShortcut("n")
                    Button("PayPayから読み込み…") { externalSource = .paypay }
                    Button("メールから読み込み…") { externalSource = .mail }
                    Button("Qaqeibo CSVを読み込み…", action: importCSV)
                } label: {
                    Label("取引を追加", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .menuStyle(.button)
                .buttonStyle(.borderedProminent)
            }
        }
        .onChange(of: ledger.month) { listLabel = nil }
        .onChange(of: statisticsType) { listLabel = nil }
    }

    private var monthNavigation: some View {
        HStack(spacing: 8) {
            Button { shiftMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("前月")
                .disabled(ledger.month.offset(by: -1) == nil)
            Button(ledger.month.title) { showingMonthPicker.toggle() }
                .font(.headline.monospacedDigit())
                .popover(isPresented: $showingMonthPicker) {
                    MonthPicker(month: ledger.month) { month in
                        ledger.selectMonth(month)
                        showingMonthPicker = false
                    }
                }
            Button { shiftMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("翌月")
                .disabled(ledger.month.offset(by: 1) == nil)
            if ledger.month != LedgerDate.today.month {
                Button {
                    ledger.selectMonth(LedgerDate.today.month)
                } label: {
                    Text("今月").font(.caption.weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.quaternary, in: .capsule)
                }
                .buttonStyle(.plain)
                .help("今月へ戻る")
            }
        }
    }

    private var statisticsPane: some View {
        MonthlyStatisticsView(
            income: ledger.incomeSummary, expenses: ledger.expenseSummary,
            type: $statisticsType,
            selectedLabel: Binding(get: { listLabel }, set: { label in
                listLabel = label
                if label != nil {
                    listType = statisticsType
                    showingStatistics = false
                }
            })
        )
    }

    private var transactionsPane: some View {
        MonthlyTransactionsView(ledger: ledger, type: $listType, label: $listLabel,
                                edit: { edit($0) }, delete: { pendingDeletion = $0 },
                                classify: { transaction, label in
                                    do {
                                        try ledger.setLabel(for: transaction.id, to: label)
                                    } catch {
                                        saveFailure = UUID()
                                    }
                                })
    }

    private func edit(_ transaction: Transaction?) {
        editor = .init(transaction: transaction, month: ledger.month)
    }

    private func shiftMonth(by offset: Int) {
        guard let next = ledger.month.offset(by: offset) else { return }
        ledger.selectMonth(next)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "選択"
        panel.message = "「書類」内の「Qaqeibo」フォルダを選択してください。"
        panel.directoryURL = ledger.folder ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Documents", directoryHint: .isDirectory)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try ledger.selectFolder(url)
                listLabel = nil
            } catch {
                present(error)
            }
        }
    }

    private func delete(_ transaction: Transaction) {
        do {
            try ledger.delete(transaction)
        } catch {
            saveFailure = UUID()
        }
    }

    private func reloadLedger() {
        do {
            try ledger.reloadFolder()
        } catch {
            present(error)
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.prompt = "取り込む"
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            do {
                let result = try ledger.importCSV(from: file)
                importMessage = "\(result.added)件を追加し、重複する\(result.skipped)件をスキップしました。"
            } catch is LedgerWriteError {
                saveFailure = UUID()
            } catch {
                present(error)
            }
        }
    }

    private func present(_ error: Error) {
        if let validation = error as? CSVError {
            csvError = validation
        } else {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

private struct MonthPicker: View {
    @State private var year: String
    @State private var month: Int
    let select: (LedgerMonth) -> Void

    init(month: LedgerMonth, select: @escaping (LedgerMonth) -> Void) {
        _year = State(initialValue: String(month.year))
        _month = State(initialValue: month.month)
        self.select = select
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            TextField("年", text: $year)
            Picker("月", selection: $month) {
                ForEach(1...12, id: \.self) { Text("\($0)月").tag($0) }
            }
            Button("表示") {
                if let year = Int(year) { select(LedgerMonth(year: year, month: month)) }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!(1...9999).contains(Int(year) ?? 0))
        }
        .padding()
        .frame(width: 176)
    }
}

private struct CSVValidationView: View {
    let error: CSVError
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("CSVを読み込めませんでした", systemImage: "exclamationmark.triangle")
                .font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                Text("\(error.line)行目")
                    .font(.system(.headline, design: .monospaced))
                    .foregroundStyle(.red)
                Text(error.message).textSelection(.enabled)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ledgerCard()
            Button("閉じる") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(24)
        .frame(width: 410)
    }
}
