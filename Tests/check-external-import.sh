#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
swiftc -module-cache-path "$check_dir/module-cache" \
    Qaqeibo/Transaction.swift Qaqeibo/TransactionCSV.swift Qaqeibo/AutoLabelRule.swift \
    Qaqeibo/ImportCandidate.swift Qaqeibo/ExternalImportParser.swift Qaqeibo/EMLMessage.swift Qaqeibo/MailImportBatch.swift \
    Qaqeibo/MailAppImport.swift \
    Qaqeibo/MonthlySummary.swift Qaqeibo/LedgerStore.swift Tests/ExternalImportChecks.swift -o "$check_dir/checks"
"$check_dir/checks"
