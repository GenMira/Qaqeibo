import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExternalImportView: View {
    enum Source: String, Identifiable {
        case paypay, mail
        var id: String { rawValue }
        var title: String { self == .paypay ? "PayPayから読み込み" : "メールから読み込み" }
    }

    let source: Source
    let ledger: LedgerStore
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [ImportCandidate]?
    @State private var revision: UUID?
    @State private var errorMessage: String?
    @State private var saveFailure: UUID?
    @State private var completed: Int?
    @State private var busy = false
    @State private var showingAutoLabelRules = false
    @State private var mailScopeOverride: MailAppImport.Scope?

    private var selectedMailScope: MailAppImport.Scope {
        mailScopeOverride ?? ledger.latestEntryDates[.yuchoMail].map(MailAppImport.Scope.sinceLastImport) ?? .all
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(source.title).font(.title2.weight(.semibold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if completed == nil {
                    Button("自動ラベル設定…") { showingAutoLabelRules = true }
                        .buttonStyle(.borderless)
                        .disabled(busy)
                }
            }
            if let completed {
                Label("\(completed)件を登録しました。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if candidates != nil {
                ImportReviewView(candidates: Binding(get: { candidates ?? [] }, set: { candidates = $0 }),
                                 busy: busy, cancel: { dismiss() }, commit: commit)
            } else {
                sourceInput
                HStack {
                    Spacer()
                    Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        // Keep the sheet size stable while switching from file selection to review and completion.
        .frame(width: 960, height: 540, alignment: .topLeading)
        .background(LedgerAppearance.background)
        .saveFailureNotice($saveFailure)
        .interactiveDismissDisabled(busy)
        .sheet(isPresented: $showingAutoLabelRules, onDismiss: reapplyRulesIfNeeded) {
            AutoLabelRulesView(ledger: ledger)
        }
    }

    @ViewBuilder private var sourceInput: some View {
        if source == .paypay {
            Text("PayPayアプリからダウンロードした個人向け利用履歴CSVを選択してください。「支払い」「送った金額」を支出、「受け取った金額」を収入として取り込みます。")
                .foregroundStyle(.secondary)
            Button("PayPayのCSVを選択…", action: chooseFile)
                .disabled(busy)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("メール.app から読み込み").font(.headline)
                Text("Mac の「メール」アプリの受信箱から、ゆうちょデビット（\(MailAppImport.sender)）の利用明細メールを直接読み込みます。")
                    .foregroundStyle(.secondary)
                mailScopePicker
                    .disabled(busy)
                Button("メール.app から読み込む", action: loadFromMailApp)
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ledgerCard()

            VStack(alignment: .leading, spacing: 10) {
                Text("ファイル・フォルダから読み込み").font(.headline)
                Text("ゆうちょデビットの利用明細を含むEMLファイル、ZIPファイル、またはフォルダを選択してください。複数選択できます。")
                    .foregroundStyle(.secondary)
                Button("ファイルやフォルダを選択…", action: chooseFile)
                    .disabled(busy)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ledgerCard()
        }
    }

    private var mailScopePicker: some View {
        let latest = ledger.latestEntryDates[.yuchoMail]
        return Picker("期間", selection: Binding(get: { selectedMailScope }, set: { scope in
            if case .sinceLastImport = scope {
                mailScopeOverride = nil
            } else {
                mailScopeOverride = scope
            }
        })) {
            if let latest {
                let scope = MailAppImport.Scope.sinceLastImport(latest)
                let cutoffDisplay = MailAppImport.cutoffDate(for: scope).map {
                    String(format: "%04d/%02d/%02d", $0.year, $0.month, $0.day)
                } ?? latest.iso8601
                Text("前回取り込み以降（\(cutoffDisplay)〜）").tag(scope)
            }
            Text("直近30日").tag(MailAppImport.Scope.last30Days)
            Text("すべての期間").tag(MailAppImport.Scope.all)
        }
        .pickerStyle(.menu)
    }

    private func showReview(_ rows: [ImportCandidate]) {
        candidates = ledger.review(rows)
        revision = ledger.revision
        errorMessage = rows.isEmpty ? "取り込める行がありません。" : nil
    }

    private func reapplyRulesIfNeeded() {
        candidates = candidates.map { ledger.reapplyLabelRules(to: $0) }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = source == .paypay
            ? [.commaSeparatedText]
            : [UTType(filenameExtension: "eml") ?? UTType(importedAs: "public.email-message"), .zip]
        panel.canChooseDirectories = source == .mail
        panel.allowsMultipleSelection = source == .mail
        panel.begin { response in
            guard response == .OK, let file = panel.url else { return }
            do {
                switch source {
                case .paypay: showReview(try ledger.payPayCandidates(from: file))
                case .mail: loadMail(from: panel.urls)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadMail(from urls: [URL]) {
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            let inputs = await MailImportBatch.read(urls)
            guard !inputs.isEmpty else {
                errorMessage = "選択した場所に .eml ファイルがありません。"
                return
            }
            showMailReview(inputs)
        }
    }

    private func loadFromMailApp() {
        let scope = selectedMailScope
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let inputs = try await MailAppImport.fetch(scope: scope)
                guard !inputs.isEmpty else {
                    errorMessage = scope == .all
                        ? "「メール」アプリの受信箱にゆうちょデビットのメールが見つかりませんでした。受信状況や迷惑メールフォルダを確認してください。"
                        : "指定期間内にゆうちょデビットのメールが「メール」アプリの受信箱で見つかりませんでした。期間を「すべての期間」に変更するか、受信状況を確認してください。"
                    return
                }
                showMailReview(inputs)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func showMailReview(_ inputs: [MailImportBatch.Input]) {
        showReview(inputs.map { input in
            switch input.result {
            case .success(let data): ExternalImportParser.mailEML(data, location: input.location)
            case .failure(let error): .rejected(location: input.location, reason: error.localizedDescription)
            }
        })
    }

    private func commit() {
        guard let candidates, let revision else { return }
        busy = true
        defer { busy = false }
        do {
            completed = try ledger.commitImport(candidates, revision: revision)
            errorMessage = nil
            saveFailure = nil
        } catch is LedgerWriteError {
            errorMessage = nil
            saveFailure = UUID()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
