/**
 * Prove and verify an owned Transact shape from a hand-built witness.
 *
 * Usage:
 *   node tests/owned-proof.js --shape transact-owned-1x2 --case base
 *   node tests/owned-proof.js --shape transact-owned-1x2 --case different-owner
 *   node tests/owned-proof.js --shape transact-owned-1x2 --case tamper-ownerfield
 *   node tests/owned-proof.js --shape transact-owned-1x2 --case zero-boundparamshash
 *   node tests/owned-proof.js --shape transact-owned-1x2 --case base \
 *     --zkey <path> --vkey <path>   # prove against a supplied key instead
 *                                    # of this file's own dev setup
 *
 * Case "base" proves one witness and checks the proof verifies, that the
 * circuit's internal npk signal matches Poseidon(ownerField, random), and
 * that its public nullifier matches Poseidon(ownerField, leafIndex) — both
 * computed independently in JavaScript. npk is read from the full witness
 * (via snarkjs wtns.calculate + the compiled .sym witness-index map), not
 * from publicSignals: npk is a private witness signal, not a public
 * output — see the public-signal-layout note at the top of
 * src/operations/TransactOwned.circom. The nullifier binds to ownerField
 * alone, so no other witness input can change it (double-spend
 * protection).
 *
 * Case "different-owner" proves two witnesses that differ only in owner,
 * and checks they produce two different npk values.
 *
 * Case "tamper-ownerfield" proves one witness honestly, confirms the real
 * proof verifies, then re-verifies the SAME proof against publicSignals
 * with a different owner spliced into the ownerField slot (the last
 * public signal — see the N+M+3 layout note in TransactOwned.circom) and
 * confirms that verification now fails. This is the on-chain-shaped
 * attack: an attacker cannot take someone else's valid transactOwned proof
 * and replay it claiming a different ownerField, because ownerField has a
 * real (nonzero) R1CS coefficient through the npk/nullifier derivations.
 *
 * Case "zero-boundparamshash" confirms the §4 IsZero gadget actually
 * rejects boundParamsHash=0 at witness-generation time (not just asserted
 * in a comment) — the edge case where an honest-but-unlucky boundParams
 * hash collides with 0 and the circuit would refuse to prove.
 *
 * Prints exactly one JSON object to stdout; judges nothing itself.
 */

const fs = require("fs");
const snarkjs = require("snarkjs");
const {
  OWNED_SHAPES,
  parseShapeArg,
  ensureCompiled,
  ensureZkey,
  parseSym,
  getPoseidon,
} = require("./lib/owned-circuit");

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i].replace(/^--/, "");
    args[key] = argv[i + 1];
  }
  return args;
}

/**
 * Builds a shared Merkle tree over `n` real input leaves (positions 0..n-1)
 * by merging them pairwise up to their smallest covering subtree, then
 * chaining upward with a fixed "0" filler sibling for the remaining
 * levels — the same convention the original single-input (n=1) witness
 * used (hash2(leaf, "0") sixteen times), generalized so n>1 inputs can
 * share one root. Not a semantically "real" sparse Merkle tree (the
 * filler isn't a true empty-subtree hash), but the circuit only checks
 * internal consistency between the public root and each input's own
 * leaf+path, so this is sufficient for a test witness.
 */
function buildSparseMerkleRootAndPaths({ hash2, leaves, depth }) {
  const n = leaves.length;
  let levelLen = 1;
  while (levelLen < n) levelLen *= 2;
  const level = leaves.slice();
  while (level.length < levelLen) level.push("0");

  const nodeLevels = [level];
  let cur = level;
  while (cur.length > 1) {
    const next = [];
    for (let i = 0; i < cur.length; i += 2) {
      next.push(hash2(cur[i], cur[i + 1]));
    }
    nodeLevels.push(next);
    cur = next;
  }
  const smallDepth = nodeLevels.length - 1;

  let node = nodeLevels[smallDepth][0];
  for (let L = smallDepth; L < depth; L++) {
    node = hash2(node, "0");
  }
  const root = node;

  const paths = [];
  for (let i = 0; i < n; i++) {
    const pathElements = [];
    let idx = i;
    for (let L = 0; L < smallDepth; L++) {
      const arr = nodeLevels[L];
      const siblingIdx = idx % 2 === 0 ? idx + 1 : idx - 1;
      pathElements.push(arr[siblingIdx]);
      idx = Math.floor(idx / 2);
    }
    for (let L = smallDepth; L < depth; L++) {
      pathElements.push("0");
    }
    paths.push({ pathElements, leafIndex: i });
  }

  return { root, paths };
}

function buildOwnedWitness({ poseidon, n, m, owner, random, boundParamsHash }) {
  const F = poseidon.F;
  const hash2 = (a, b) => F.toString(poseidon([a, b]));
  const hash3 = (a, b, c) => F.toString(poseidon([a, b, c]));

  const token = "999";
  const DEPTH = 16;
  const TOTAL_VALUE = "1000";

  const randomIn = [];
  const valueIn = [];
  const npkIn = [];
  const leaves = [];
  for (let i = 0; i < n; i++) {
    // index 0 uses `random` directly so n=1 shapes keep the exact npk/leaf
    // formula the base case has always checked; i>=1 derives distinct
    // randomness so multi-input shapes don't reuse one note's npk.
    const r = i === 0 ? random : hash2(random, String(i));
    const v = i === 0 ? TOTAL_VALUE : "0";
    const npk_i = hash2(owner, r);
    randomIn.push(r);
    valueIn.push(v);
    npkIn.push(npk_i);
    leaves.push(hash3(npk_i, token, v));
  }

  const { root: merkleRoot, paths } = buildSparseMerkleRootAndPaths({
    hash2,
    leaves,
    depth: DEPTH,
  });

  const nullifiers = [];
  for (let i = 0; i < n; i++) {
    nullifiers.push(hash2(owner, String(i)));
  }

  const npkOut = [];
  const valueOut = [];
  const commitmentsOut = [];
  for (let j = 0; j < m; j++) {
    const npkOutJ = hash2(String(2000 + j), "1");
    const valueOutJ = j === 0 ? TOTAL_VALUE : "0";
    npkOut.push(npkOutJ);
    valueOut.push(valueOutJ);
    commitmentsOut.push(hash3(npkOutJ, token, valueOutJ));
  }

  const pathElements = [];
  const leavesIndices = [];
  for (let i = 0; i < n; i++) {
    pathElements.push(...paths[i].pathElements);
    leavesIndices.push(String(paths[i].leafIndex));
  }

  const input = {
    merkleRoot,
    boundParamsHash,
    nullifiers,
    commitmentsOut,
    ownerField: owner,
    token,
    randomIn,
    valueIn,
    pathElements,
    leavesIndices,
    npkOut,
    valueOut,
  };

  return { input, npkExpected: npkIn[0], nullifierExpected: nullifiers[0] };
}

async function proveAndGetNpk({
  paths,
  zkeyPath,
  poseidon,
  n,
  m,
  owner,
  random,
}) {
  const { input, npkExpected, nullifierExpected } = buildOwnedWitness({
    poseidon,
    n,
    m,
    owner,
    random,
    boundParamsHash: "555",
  });

  // Compute the full witness once (in memory) and prove from it directly,
  // rather than snarkjs.groth16.fullProve (which only returns publicSignals
  // — npk and nullifier derivation are private signals now, not public
  // outputs; see the module doc comment above).
  const wtns = { type: "mem" };
  await snarkjs.wtns.calculate(input, paths.wasm, wtns);
  const fullWitness = await snarkjs.wtns.exportJson(wtns);

  const { proof, publicSignals } = await snarkjs.groth16.prove(zkeyPath, wtns);

  const symMap = parseSym(paths.sym);
  const npkWitnessIdx = symMap.get(`main.npk[0]`);
  if (npkWitnessIdx === undefined) {
    throw new Error(`main.npk[0] not found in ${paths.sym}`);
  }
  const nullifierWitnessIdx = symMap.get(`main.nullifiers[0]`);
  if (nullifierWitnessIdx === undefined) {
    throw new Error(`main.nullifiers[0] not found in ${paths.sym}`);
  }
  const npkFromWitness = fullWitness[npkWitnessIdx].toString();
  const nullifierFromWitness = fullWitness[nullifierWitnessIdx].toString();

  return {
    proof,
    publicSignals,
    npkFromWitness,
    npkExpected,
    nullifierFromWitness,
    nullifierExpected,
  };
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const shapeName = parseShapeArg(args.shape);
  const { n, m } = OWNED_SHAPES[shapeName];

  const paths = ensureCompiled(shapeName);

  if (args.case === "zero-boundparamshash") {
    // Edge case for TransactOwned.circom's §4 comment ("A hash essentially
    // never outputs exactly 0 ... giving boundParamsHash a real, nonzero
    // R1CS coefficient"): confirms the IsZero gadget actually REJECTS a
    // witness where boundParamsHash is literally 0 (an honest-but-unlucky
    // hash collision, or a malformed proof attempt), rather than that
    // claim being merely asserted in a comment. Needs only the compiled
    // wasm — no zkey/proving involved.
    const poseidonForZero = await getPoseidon();
    const { input } = buildOwnedWitness({
      poseidon: poseidonForZero,
      n,
      m,
      owner: "123456789012345678901234567890123456789",
      random: "424242",
      boundParamsHash: "0",
    });
    let rejected = false;
    let messageMentionsAssert = false;
    try {
      await snarkjs.wtns.calculate(input, paths.wasm, { type: "mem" });
    } catch (err) {
      rejected = true;
      messageMentionsAssert = /assert/i.test(err.message || "");
    }
    console.log(
      JSON.stringify({
        rejected,
        message_mentions_assert: messageMentionsAssert,
      }),
    );
    process.exit(0);
  }

  // --zkey/--vkey let a caller supply a key from outside this module's own
  // dev setup — e.g. the ceremony check proves against a contributed
  // ceremony zkey, not this file's throwaway test key. Default behavior
  // (no flags) is unchanged.
  const { zkeyPath, vkeyPath } =
    args.zkey && args.vkey
      ? { zkeyPath: args.zkey, vkeyPath: args.vkey }
      : ensureZkey(paths.r1cs, paths.outdir);
  const poseidon = await getPoseidon();

  const OWNER_A = "123456789012345678901234567890123456789";
  const OWNER_B = "987654321098765432109876543210987654321";
  const RANDOM_A = "424242";

  if (args.case === "base") {
    const {
      proof,
      publicSignals,
      npkFromWitness,
      npkExpected,
      nullifierFromWitness,
      nullifierExpected,
    } = await proveAndGetNpk({
      paths,
      zkeyPath,
      poseidon,
      n,
      m,
      owner: OWNER_A,
      random: RANDOM_A,
    });

    const vkey = JSON.parse(fs.readFileSync(vkeyPath, "utf-8"));
    const verified = await snarkjs.groth16.verify(vkey, publicSignals, proof);
    const npk_matches_js_poseidon = npkFromWitness === npkExpected;
    const nullifier_matches_js_poseidon =
      nullifierFromWitness === nullifierExpected;

    console.log(
      JSON.stringify({
        verified,
        npk_matches_js_poseidon,
        nullifier_matches_js_poseidon,
      }),
    );
    process.exit(0);
  }

  if (args.case === "different-owner") {
    const a = await proveAndGetNpk({
      paths,
      zkeyPath,
      poseidon,
      n,
      m,
      owner: OWNER_A,
      random: RANDOM_A,
    });
    const b = await proveAndGetNpk({
      paths,
      zkeyPath,
      poseidon,
      n,
      m,
      owner: OWNER_B,
      random: RANDOM_A,
    });

    const npk_differs = a.npkFromWitness !== b.npkFromWitness;
    console.log(JSON.stringify({ npk_differs }));
    process.exit(0);
  }

  if (args.case === "tamper-ownerfield") {
    const { proof, publicSignals } = await proveAndGetNpk({
      paths,
      zkeyPath,
      poseidon,
      n,
      m,
      owner: OWNER_A,
      random: RANDOM_A,
    });

    const vkey = JSON.parse(fs.readFileSync(vkeyPath, "utf-8"));
    const genuine_verified = await snarkjs.groth16.verify(
      vkey,
      publicSignals,
      proof,
    );

    // Public signal order is [merkleRoot, boundParamsHash, nullifiers[N],
    // commitmentsOut[M], ownerField] (TransactOwned.circom's public-signal-
    // layout note) — ownerField is always the last entry.
    const tamperedSignals = publicSignals.slice();
    tamperedSignals[tamperedSignals.length - 1] = OWNER_B;
    const tampered_verified = await snarkjs.groth16.verify(
      vkey,
      tamperedSignals,
      proof,
    );

    console.log(JSON.stringify({ genuine_verified, tampered_verified }));
    process.exit(0);
  }

  throw new Error(`Unknown --case value: ${args.case}`);
}

main().catch((err) => {
  console.error(err.stack || String(err));
  process.exit(1);
});
