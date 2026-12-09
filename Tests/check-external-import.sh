#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
swiftc Qaqeibo/Transaction.swift Qaqeibo/TransactionCSV.swift     Qaqeibo/ImportCandidate.swift Qaqeibo/ExternalImportParser.swift Qaqeibo/EMLMessage.swift Qaqeibo/MailImportBatch.swift     Qaqeibo/MonthlySummary.swift Qaqeibo/LedgerStore.swift     Tests/ExternalImportChecks.swift -o "$check_dir/checks"
"$check_dir/checks"
