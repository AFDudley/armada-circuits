/**
 * Acceptance probe: the owned Transact shapes' compiled public-signal
 * layout is exactly N+M+3 (merkleRoot, boundParamsHash, nullifiers[N],
 * commitmentsOut[M], ownerField), with zero circuit outputs — matching
 * PrivacyPool.sol::verifyOwned's `inputs` array exactly (PrivacyPool.sol:
 * 578-590) and ArmadaLean.TransactOwned's `TransactOwnedPublic` (exactly
 * these 5 fields). See the public-signal-layout note at the top of
 * src/operations/TransactOwned.circom for the full rationale: if npk or
 * any other signal were a circuit output, every real proof would revert
 * on-chain with "IC length does not match input count" (SnarkTypes.sol),
 * since circom makes every `signal output` unconditionally public.
 *
 * Reads each shape's compiled .r1cs (via snarkjs r1cs export json, same
 * path tests/check-owned-public-inputs.js already uses) for the real,
 * compiler-reported `nOutputs` and `nPubInputs` — not a hand count.
 *
 * Prints exactly one JSON object to stdout; judges nothing itself.
 */

const {
  OWNED_SHAPES,
  ensureCompiled,
  exportR1csJson,
} = require("./lib/owned-circuit");

function main() {
  const layouts = {};
  for (const [shapeName, { n, m }] of Object.entries(OWNED_SHAPES)) {
    const paths = ensureCompiled(shapeName);
    const r1cs = exportR1csJson(paths.r1cs, paths.outdir);
    layouts[shapeName] = {
      nOutputs: r1cs.nOutputs,
      nPubInputs: r1cs.nPubInputs,
      expectedNPubInputs: n + m + 3,
      matches: r1cs.nOutputs === 0 && r1cs.nPubInputs === n + m + 3,
    };
  }
  const mismatched = Object.entries(layouts)
    .filter(([, l]) => !l.matches)
    .map(([shapeName]) => shapeName);
  console.log(JSON.stringify({ layouts, mismatched_shapes: mismatched }));
  process.exit(0);
}

main();
