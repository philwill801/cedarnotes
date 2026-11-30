#!/bin/bash
# Compile and run the CedarNotes importer tests. Needs only a Swift toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
echo "==> Compiling importer + tests"
swiftc -O -o /tmp/cedarnotes-importer-tests Sources/CedarNotes/Import/NotesImporter.swift tests/ImporterTests/main.swift
echo "==> Running tests"
/tmp/cedarnotes-importer-tests tests/ImporterTests/fixtures
