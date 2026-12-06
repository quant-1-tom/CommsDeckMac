#!/bin/bash
# Runs the pinned self-checks and captures the pass/fail line for CI.
#
# Usage, from the repository root:
#   scripts/ci-self-check.sh
#
# Outputs (both inside the git-ignored .build/ folder):
#   .build/self-check-output.txt   full self-test output
#   .build/self-check-summary.txt  the "N passed, M failed" line
#   .build/commsdeck-selfcheck.json the machine-readable count the runner saves
#
# The script exits with the self-test's status, so CI fails when a check fails.
set -u

cd "$(dirname "$0")/.." || exit 1

swift build --disable-sandbox || exit 1

set -o pipefail
mkdir -p .build
.build/debug/CommsDeckSelfTest 2>&1 | tee .build/self-check-output.txt
status=$?
grep -E '^[0-9]+ passed, [0-9]+ failed' .build/self-check-output.txt \
  > .build/self-check-summary.txt || true
exit "$status"
