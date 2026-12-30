#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Timing tests that failed under load and passed alone are listed at the end (scripts/timing-step.sh appends to this file).
TIMING_NOTES="$(mktemp)"; export TIMING_NOTES
trap '[ -s "$TIMING_NOTES" ] && { echo "Slow under load, passed alone:"; sed "s/^/  /" "$TIMING_NOTES"; }; rm -f "$TIMING_NOTES"' EXIT

# Cheap static guards first, so a mistake in a document or a name shows in the first minute.
python3 -I scripts/gen-automation-sources.py --check
python3 -I scripts/ip-guard.py
# AI access is part of the Mac app only: no other target may compile it.
python3 -I scripts/check-no-ai-access-outside-mac.py
python3 -I scripts/copy-guard.py --self-test
python3 -I scripts/copy-guard.py
python3 -I scripts/check-doc-paths.py
python3 -I scripts/tests/test_check_doc_paths.py
python3 -I scripts/licence-headers.py --check
# Rename stage 2 (A1): every use of the old working-title name must be covered by scripts/name-guard.json.
python3 -I scripts/tests/test_name_guard.py
python3 -I scripts/name-guard.py --check
python3 -I scripts/tests/test_gen_acknowledgements.py
python3 -I scripts/tests/test_check_entitlements.py
python3 -I scripts/tests/test_asc_dev_profile.py
python3 -I scripts/tests/test_profiles.py
python3 -I scripts/tests/test_appcast.py
python3 -I tools/store-assets/test_check.py
bash scripts/tests/test_release_scripts.sh
bash scripts/tests/test_timing_step.sh
python3 -I scripts/mcp-smoke.py --self-test
python3 -I scripts/tests/test_mcpb.py
bash scripts/test-install-dev.sh
bash scripts/tests/test_cutover_safety.sh
pnpm --dir web/editor typecheck

# Fast pass: the 10k-note timing gates are skipped, cheap ones use loose bounds (ruling R29).
swift test --package-path Packages/TheoNotesCore
pnpm --dir web/editor test
# The editor specs need a free port: an own one unless BAERCHEN_E2E_PORT is set (see web/editor/playwright.config.ts).
BAERCHEN_E2E_PORT="${BAERCHEN_E2E_PORT:-$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')}" \
  pnpm --dir web/editor e2e
xcodegen generate
bash scripts/check-identities.sh
bash scripts/tests/test_check_identities.sh
xcodebuild -project TheoNotes.xcodeproj -scheme TheoNotes -configuration Debug \
  -derivedDataPath build/DerivedData test
# The licence list must cover the app that was just built (every file in its Resources).
python3 -I scripts/gen-acknowledgements.py --check
# Perf pass (R29): every `.perf` test (named `testPerf…`), strict and one at a time.
# A timing failure under load counts only if it also fails alone (scripts/timing-step.sh reruns each failed test once).
BAERCHEN_PERF=1 bash scripts/timing-step.sh '/testPerf' -- swift test --package-path Packages/TheoNotesCore --no-parallel
# CLI timing gates (list, outline, search-in): measured in a release build, as users get one; the debug pass above skips them.
BAERCHEN_PERF=1 bash scripts/timing-step.sh \
  'ReadCommandsPerfTests/testPerfListAllFieldsJSON10k|SectionCommandsPerfTests/testPerfOutlineJSON500KB|SectionCommandsPerfTests/testPerfSearchInJSON500KB' -- \
  swift test -c release -Xswiftc -enable-testing --package-path Packages/TheoNotesCore --no-parallel
