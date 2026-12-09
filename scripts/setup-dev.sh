#!/usr/bin/env bash
set -euo pipefail

# Development trusted setup.
# WARNING: This produces an UNSAFE deterministic setup suitable only for local
# testing and CI. Production artifacts require a secure multi-party ceremony.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$ROOT/build"
PTAU_DIR="$BUILD_DIR/ptau"

# All circuit shapes (must match compile.sh)
SHAPES=(
  "1,1" "1,2" "2,2" "2,3" "8,4"
  "2,1" "3,1" "4,1" "5,1" "6,1" "7,1" "8,1"
  "3,2" "4,2" "5,2" "6,2"
  "1,3" "3,3" "4,3"
  "1,1,1x1_owned" "1,2,1x2_owned" "1,3,1x3_owned" "1,4,1x4_owned"
  "2,1,2x1_owned" "2,2,2x2_owned" "2,3,2x3_owned" "2,4,2x4_owned"
  "3,1,3x1_owned" "3,2,3x2_owned" "3,3,3x3_owned" "3,4,3x4_owned"
  "4,1,4x1_owned" "4,2,4x2_owned" "4,3,4x3_owned" "4,4,4x4_owned"
  "5,1,5x1_owned" "5,2,5x2_owned" "5,3,5x3_owned" "5,4,5x4_owned"
  "6,1,6x1_owned" "6,2,6x2_owned" "6,3,6x3_owned" "6,4,6x4_owned"
  "7,1,7x1_owned" "7,2,7x2_owned" "7,3,7x3_owned" "7,4,7x4_owned"
  "8,1,8x1_owned" "8,2,8x2_owned" "8,3,8x3_owned" "8,4,8x4_owned"
)

echo "Running development trusted setup..."

mkdir -p "$PTAU_DIR"

# Phase 1: Powers of Tau (shared across all circuits)
# Power 17 = 2^17 = 131072 constraints max. Covers all 51 shapes (19 plain
# + the full 32-shape owned matrix, N=1..8 nullifiers by M=1..4
# commitments; see contracts/specs/derived-arx-213.spec.json).
# Largest shape (8x4_owned) has ~87.7k constraints.
POT_POWER=17
POT_FILE="$PTAU_DIR/pot${POT_POWER}_final.ptau"

if [ ! -f "$POT_FILE" ]; then
  echo "Phase 1: Powers of Tau (bn128, power ${POT_POWER})..."
  echo "armada-dev-entropy" | snarkjs powersoftau new bn128 $POT_POWER "$PTAU_DIR/pot${POT_POWER}_0000.ptau"
  echo "armada-contribution-entropy" | snarkjs powersoftau contribute "$PTAU_DIR/pot${POT_POWER}_0000.ptau" \
    "$PTAU_DIR/pot${POT_POWER}_0001.ptau" --name="dev"
  snarkjs powersoftau prepare phase2 "$PTAU_DIR/pot${POT_POWER}_0001.ptau" \
    "$POT_FILE"
  echo "  → $POT_FILE"
else
  echo "Phase 1: Using existing $POT_FILE"
fi

# Phase 2: Per-circuit zkey generation
for shape_csv in "${SHAPES[@]}"; do
  IFS=',' read -r n m name_override <<< "$shape_csv"
  shape="${name_override:-${n}x${m}}"
  R1CS="$BUILD_DIR/$shape/main_${shape}.r1cs"
  ZKEY_DIR="$BUILD_DIR/$shape"

  if [ ! -f "$R1CS" ]; then
    echo "  SKIP $shape (no .r1cs — run compile first)"
    continue
  fi

  echo "Phase 2: $shape..."

  # Initial zkey (ceremony start)
  snarkjs groth16 setup "$R1CS" "$POT_FILE" "$ZKEY_DIR/0000.zkey"

  # Contribution
  echo "armada-zkey-contribution" | snarkjs zkey contribute "$ZKEY_DIR/0000.zkey" \
    "$ZKEY_DIR/final.zkey" --name="dev"

  # Export verification key
  snarkjs zkey export verificationkey "$ZKEY_DIR/final.zkey" \
    "$ZKEY_DIR/vkey.json"

  echo "  → $ZKEY_DIR/final.zkey"
  echo "  → $ZKEY_DIR/vkey.json"
done

# Ledger circuit (not a pool shape — compiled separately by
# scripts/compile-ledger.sh, so it is not in the SHAPES array above).
LEDGER_DIR="$BUILD_DIR/ledger"
LEDGER_R1CS="$LEDGER_DIR/main_ledger.r1cs"

if [ ! -f "$LEDGER_R1CS" ]; then
  echo "  SKIP ledger (no .r1cs — run scripts/compile-ledger.sh first)"
else
  echo "Phase 2: ledger..."
  snarkjs groth16 setup "$LEDGER_R1CS" "$POT_FILE" "$LEDGER_DIR/0000.zkey"
  echo "armada-zkey-contribution" | snarkjs zkey contribute "$LEDGER_DIR/0000.zkey" \
    "$LEDGER_DIR/final.zkey" --name="dev"
  snarkjs zkey export verificationkey "$LEDGER_DIR/final.zkey" \
    "$LEDGER_DIR/vkey.json"
  echo "  → $LEDGER_DIR/final.zkey"
  echo "  → $LEDGER_DIR/vkey.json"
fi

echo "Dev setup complete."
echo "WARNING: These keys are NOT secure. Do not use on mainnet."
