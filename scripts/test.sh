#!/usr/bin/env bash
set -euo pipefail

# Run circuit tests and static analysis.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"

cd "$ROOT"

echo "Running static analysis..."
npm run lint:circom

echo "Compiling circuit shapes..."
# Uses the repo's own circom2 (installed by npm ci), not a global "circom"
# on PATH -- same convention as scripts/check-owned-build.sh.
export CIRCOM_BIN="$ROOT/node_modules/.bin/circom2"
bash scripts/compile.sh

echo "Generating dev trusted setup..."
bash scripts/setup-dev.sh

echo "Running circuit tests..."
node tests/run-all.js
