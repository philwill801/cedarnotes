#!/bin/bash
# Compile and run the CedarNotes test suites. Needs only a Swift toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Compiling importer + tests"
swiftc -O -o /tmp/cedarnotes-importer-tests Sources/CedarNotes/Import/NotesImporter.swift tests/ImporterTests/main.swift
echo "==> Running importer tests"
/tmp/cedarnotes-importer-tests tests/ImporterTests/fixtures

echo "==> Compiling ask-transcript tests"
swiftc -O -o /tmp/cedarnotes-ask-tests Sources/CedarNotes/Summarize/AskTranscript.swift tests/AskTests/main.swift
echo "==> Running ask-transcript tests"
/tmp/cedarnotes-ask-tests

echo "==> Compiling exporter + tests"
swiftc -O -o /tmp/cedarnotes-exporter-tests Sources/CedarNotes/Import/NotesExporter.swift tests/ExporterTests/main.swift
echo "==> Running exporter tests"
/tmp/cedarnotes-exporter-tests
