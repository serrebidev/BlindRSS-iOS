#!/bin/sh
# Offline tests for the pure full-text logic in HTMLText.swift.
# The build Mac has no Xcode, so XCTest cannot run here; this harness
# compiles the real HTMLText.swift with small stubs and runs the same
# assertions the XCTest suite (BlindRSSTests/FullTextAuditTests.swift)
# encodes. Usage: tools/offline-tests/run.sh [fixtures-dir]
set -e
cd "$(dirname "$0")/../.."
FIXTURES="${1:-tools/fixtures}"
OUT="$(mktemp -d)/offline-tests"
swiftc -O -o "$OUT" BlindRSS/Services/HTMLText.swift tools/offline-tests/stubs.swift tools/offline-tests/main.swift
"$OUT" "$FIXTURES"
