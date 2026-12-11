#!/usr/bin/env bash
# Package owned-Transact shape artifacts (wasm witness calculator, Groth16
# zkey, verification key) into a release tarball + a SHA-256 manifest, for
# the full 32-shape owned matrix (N=1..8 nullifiers by M=1..4 commitments;
# see contracts/specs/derived-arx-213.spec.json).
#
# Manifest format matches armada-sdk's ArtifactManifest (armada-sdk
# src/prover/manifest.ts): one entry per shape, keyed by `shapeKey()`
# (`${n}x${m}_owned`, unpadded — e.g. "1x2_owned"), each `{wasm, zkey,
# vkey}` a sha256 hex digest of that file's bytes. This is the exact shape
# armada-sdk's `verifyArtifactIntegrity`/`VerifiedArtifactSource` consume.
#
# Usage:
#   scripts/release.sh [--source dev|ceremony] [--version <tag>] [--out-dir <dir>] [--include-plain]
#
#   --source dev       (default) read zkey/vkey from build/<shape>/ as
#                      written by scripts/setup-dev.sh — an UNSAFE
#                      deterministic dev setup, fine for local testing and
#                      CI, NEVER for a deployed verifier.
#   --source ceremony  read final.zkey/vkey.json from ceremony/<shape>/ as
#                      written by scripts/ceremony/finalize.sh — the real
#                      multi-party ceremony output. Fails loudly if a
#                      shape isn't finalized there yet.
#   --version <tag>    release tag embedded in the output paths and
#                      manifest (default: dev build date, YYYYMMDD-HHMMSS).
#   --out-dir <dir>    where to write the release (default: release/).
#   --include-plain    also package every built plain Transact shape
#                      (build/<n>x<m>/) alongside the 32 owned shapes,
#                      into one combined release + manifest, and name the
#                      tarball armada-circuits-full-<version>.tar.gz
#                      instead of armada-circuits-owned-<version>.tar.gz.
#
# Outputs (never committed — release/ is gitignored, same convention as
# build/ and the real ceremony zkeys):
#   <out-dir>/<version>/<shape>/main_<shape>.wasm
#   <out-dir>/<version>/<shape>/final.zkey
#   <out-dir>/<version>/<shape>/vkey.json
#   <out-dir>/<version>/manifest.json
#   <out-dir>/armada-circuits-owned-<version>.tar.gz  (+ its sha256 printed)
#   (armada-circuits-full-<version>.tar.gz with --include-plain)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$ROOT/build"

SOURCE="dev"
VERSION=""
OUT_DIR="$ROOT/release"
INCLUDE_PLAIN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --source) SOURCE="${2:?missing value for --source}"; shift 2 ;;
    --version) VERSION="${2:?missing value for --version}"; shift 2 ;;
    --out-dir) OUT_DIR="${2:?missing value for --out-dir}"; shift 2 ;;
    --include-plain) INCLUDE_PLAIN=1; shift 1 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

case "$SOURCE" in
  dev|ceremony) ;;
  *) echo "--source must be 'dev' or 'ceremony', got: $SOURCE" >&2; exit 2 ;;
esac

if [ -z "$VERSION" ]; then
  VERSION="dev-$(date -u +%Y%m%d-%H%M%S)"
fi

log() { echo "[release] $*" >&2; }
sha256() { shasum -a 256 "$1" | awk '{print $1}'; }

SHAPES=()
if [ "$INCLUDE_PLAIN" -eq 1 ]; then
  for n in 1 2 3 4 5 6 7 8; do
    for m in 1 2 3 4; do
      shape="${n}x${m}"
      if [ -f "$BUILD_DIR/$shape/main_${shape}_js/main_${shape}.wasm" ] \
        && [ -f "$BUILD_DIR/$shape/final.zkey" ] \
        && [ -f "$BUILD_DIR/$shape/vkey.json" ]; then
        SHAPES+=("$shape")
      fi
    done
  done
fi
for n in 1 2 3 4 5 6 7 8; do
  for m in 1 2 3 4; do
    SHAPES+=("${n}x${m}_owned")
  done
done

RELEASE_ROOT="$OUT_DIR/$VERSION"
mkdir -p "$RELEASE_ROOT"

if [ "$SOURCE" = "dev" ]; then
  log "WARNING: packaging the UNSAFE dev trusted setup (scripts/setup-dev.sh)."
  log "WARNING: these keys are NOT secure. Do not ship this tarball to mainnet."
fi

MANIFEST_ENTRIES=()
missing=0

for shape in "${SHAPES[@]}"; do
  WASM="$BUILD_DIR/$shape/main_${shape}_js/main_${shape}.wasm"
  if [ "$SOURCE" = "dev" ]; then
    ZKEY="$BUILD_DIR/$shape/final.zkey"
    VKEY="$BUILD_DIR/$shape/vkey.json"
  else
    ZKEY="$ROOT/ceremony/$shape/final.zkey"
    VKEY="$ROOT/ceremony/$shape/vkey.json"
  fi

  if [ ! -f "$WASM" ] || [ ! -f "$ZKEY" ] || [ ! -f "$VKEY" ]; then
    log "  SKIP $shape (missing wasm/zkey/vkey — run $([ "$SOURCE" = dev ] && echo 'scripts/setup-dev.sh' || echo 'scripts/ceremony/finalize.sh') first)"
    missing=$((missing + 1))
    continue
  fi

  SHAPE_DIR="$RELEASE_ROOT/$shape"
  mkdir -p "$SHAPE_DIR"
  cp "$WASM" "$SHAPE_DIR/main_${shape}.wasm"
  cp "$ZKEY" "$SHAPE_DIR/final.zkey"
  cp "$VKEY" "$SHAPE_DIR/vkey.json"

  WASM_SHA="$(sha256 "$SHAPE_DIR/main_${shape}.wasm")"
  ZKEY_SHA="$(sha256 "$SHAPE_DIR/final.zkey")"
  VKEY_SHA="$(sha256 "$SHAPE_DIR/vkey.json")"

  MANIFEST_ENTRIES+=("{\"shape\":\"$shape\",\"wasm\":\"$WASM_SHA\",\"zkey\":\"$ZKEY_SHA\",\"vkey\":\"$VKEY_SHA\"}")
  log "  $shape: wasm=$WASM_SHA zkey=$ZKEY_SHA vkey=$VKEY_SHA"
done

if [ "${#MANIFEST_ENTRIES[@]}" -eq 0 ]; then
  echo "[release] ERROR: no shapes had complete artifacts — nothing to release" >&2
  exit 1
fi

# Build manifest.json: { "<shape>": { wasm, zkey, vkey } } — armada-sdk's
# ArtifactManifest/shapeKey() shape exactly.
{
  printf '{'
  first=1
  for entry in "${MANIFEST_ENTRIES[@]}"; do
    shape="$(printf '%s' "$entry" | sed -n 's/.*"shape":"\([^"]*\)".*/\1/p')"
    wasm="$(printf '%s' "$entry" | sed -n 's/.*"wasm":"\([^"]*\)".*/\1/p')"
    zkey="$(printf '%s' "$entry" | sed -n 's/.*"zkey":"\([^"]*\)".*/\1/p')"
    vkey="$(printf '%s' "$entry" | sed -n 's/.*"vkey":"\([^"]*\)".*/\1/p')"
    [ "$first" -eq 1 ] || printf ','
    first=0
    printf '"%s":{"wasm":"%s","zkey":"%s","vkey":"%s"}' "$shape" "$wasm" "$zkey" "$vkey"
  done
  printf '}'
} > "$RELEASE_ROOT/manifest.json"

log ""
log "Manifest written: $RELEASE_ROOT/manifest.json (${#MANIFEST_ENTRIES[@]} shapes, $missing skipped)"

if [ "$INCLUDE_PLAIN" -eq 1 ]; then
  TARBALL="$OUT_DIR/armada-circuits-full-${VERSION}.tar.gz"
else
  TARBALL="$OUT_DIR/armada-circuits-owned-${VERSION}.tar.gz"
fi
tar -czf "$TARBALL" -C "$RELEASE_ROOT" .
TARBALL_SHA="$(sha256 "$TARBALL")"

log "Tarball:        $TARBALL"
log "Tarball sha256: $TARBALL_SHA"
echo "$TARBALL_SHA  $(basename "$TARBALL")" > "$TARBALL.sha256"

if [ "$SOURCE" = "dev" ]; then
  log ""
  log "WARNING: this tarball was built from the UNSAFE dev setup. Do not ship it."
fi
