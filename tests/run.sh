#!/usr/bin/env bash
# Run every tests/test_*.sh and print a summary. Exit non-zero on failure.
# Intended for a disposable container without network access, for example:
#   podman run --rm --network=none -v "$PWD:/src:Z" docker.io/library/ubuntu:24.04 bash /src/tests/run.sh
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_FILE="$(mktemp)"
export RESULTS_FILE
trap 'rm -f "$RESULTS_FILE"' EXIT

failed_files=0
for f in "$TESTS_DIR"/test_*.sh; do
  echo "# --- $(basename "$f")"
  bash "$f" || failed_files=$((failed_files + 1))
done

awk '{run += $2; failed += $3; skipped += $4}
  END {printf "# TOTAL: %d tests, %d passed, %d failed, %d skipped\n", run, run - failed - skipped, failed, skipped}' "$RESULTS_FILE"
[[ $failed_files -eq 0 ]]
