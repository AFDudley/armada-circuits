pragma circom 2.0.0;

/**
 * Armada TransactOwned Circuit
 *
 * A Transact variant for a note owned by a contract instead of a user
 * keypair. See Transact.circom for the base design; this file only
 * documents what differs.
 *
 * Public inputs: [merkleRoot, boundParamsHash, nullifiers[N], commitmentsOut[M], ownerField]
 * Public outputs: none.
 *
 * ownerField = uint256(uint160(owner)), supplied by the calling contract.
 * The on-chain verifier checks ownerField against msg.sender, so the
 * caller itself is the authorization and no EdDSA signature is needed.
 *
 * PUBLIC SIGNAL LAYOUT IS CONSENSUS-CRITICAL (N+M+3, not 2N+M+4):
 * PrivacyPool.sol::verifyOwned builds its `inputs` array as exactly
 * [merkleRoot, boundParamsHash, nullifiers[N], commitmentsOut[M], ownerField]
 * (PrivacyPool.sol:578-590) and SnarkTypes.sol::verify hard-requires
 * `vk.ic.length == inputs.length + 1`. In circom, every `signal output` is
 * unconditionally public — it is prepended to the public-signal vector
 * ahead of the `public [...]` inputs declared on `component main`. If this
 * circuit's note public key (npk) were a circuit output, the compiled
 * verifying key would have 2N+M+4 public signals while the contract only
 * ever supplies N+M+3, so every real proof would revert with "IC length
 * does not match input count" — the proof would be mathematically valid
 * and still unusable on-chain. Confirmed against ArmadaLean.TransactOwned,
 * which models `TransactOwnedPublic` with exactly these 5 fields and
 * explicitly notes npk and the internal transcript hash are "deterministic
 * functions of the witness with nothing external to check them against" —
 * i.e. never public. So npk below is a plain (private) signal, not an
 * output, and the boundParamsHash binding check (§4) never derives any
 * named signal, private or public.
 *
 * npk[i] = Poseidon(ownerField, randomIn[i]) replaces the master-public-key
 * derivation in Transact.circom. It stays a *private* signal: the soundness
 * property it must provide — that only the note's true owner can spend it —
 * comes entirely from the in-circuit equality chain
 *   npk[i] = Poseidon(ownerField, randomIn[i])
 *   leaf    = Poseidon(npk[i], token, valueIn[i])
 *   merkleRoot === MerkleTreeProof(leaf, ...)
 * i.e. a satisfying witness must know a `randomIn[i]` that makes `npk[i]`
 * match the npk baked into some real leaf under the public root, for the
 * SAME ownerField the proof publishes. A prover who is not that note's
 * owner cannot find such a randomIn[i] (Poseidon preimage resistance), so
 * cannot produce a satisfying witness — regardless of whether npk is ever
 * read back on-chain. Exposing npk as a public output would add nothing to
 * this argument (nothing on-chain checks it against anything), while
 * breaking the public-signal contract above.
 *
 * §4 (near the bottom of this file) uses circomlib's `IsZero` purely to
 * give boundParamsHash a real R1CS coefficient — see the comment there.
 */

include "../../node_modules/circomlib/circuits/poseidon.circom";
include "../../node_modules/circomlib/circuits/bitify.circom";
include "../../node_modules/circomlib/circuits/comparators.circom";
include "../lib/merkle.circom";

template TransactOwned(N, M) {
  // ── Public inputs ──────────────────────────────────────────
  signal input merkleRoot;
  signal input boundParamsHash;
  signal input nullifiers[N];
  signal input commitmentsOut[M];
  signal input ownerField;

  // ── Private witness: token ──────────────────────────────────
  signal input token;

  // ── Private witness: input notes (×N) ──────────────────────
  signal input randomIn[N];
  signal input valueIn[N];
  signal input pathElements[N * 16];
  signal input leavesIndices[N];

  // ── Private witness: output notes (×M) ─────────────────────
  signal input npkOut[M];
  signal input valueOut[M];

  // ── Private (internal) signals ──────────────────────────────
  // Not a circuit output — see the public-signal-layout note above. The
  // boundParamsHash binding check (§4) needs no intermediate signal.
  signal npk[N];

  // ════════════════════════════════════════════════════════════
  // CONSTRAINTS
  // ════════════════════════════════════════════════════════════

  // 1. Process each input note
  component npkHashes[N];
  component commHashes[N];
  component merkleProofs[N];
  component nullifierHashes[N];

  for (var i = 0; i < N; i++) {
    // 1a. Derive the owned note's public key: npk = Poseidon(ownerField, random)
    npkHashes[i] = Poseidon(2);
    npkHashes[i].inputs[0] <== ownerField;
    npkHashes[i].inputs[1] <== randomIn[i];
    npk[i] <== npkHashes[i].out;

    // 1b. Compute commitment: commitment = Poseidon(npk, token, value)
    commHashes[i] = Poseidon(3);
    commHashes[i].inputs[0] <== npk[i];
    commHashes[i].inputs[1] <== token;
    commHashes[i].inputs[2] <== valueIn[i];

    // 1c. Verify Merkle membership of this commitment
    merkleProofs[i] = MerkleTreeProof(16);
    merkleProofs[i].leaf <== commHashes[i].out;
    for (var j = 0; j < 16; j++) {
      merkleProofs[i].pathElements[j] <== pathElements[i * 16 + j];
    }
    merkleProofs[i].pathIndices <== leavesIndices[i];

    // Root must match public merkleRoot
    merkleRoot === merkleProofs[i].root;

    // 1d. Derive nullifier: nullifier = Poseidon(ownerField, leafIndex).
    // ownerField replaces a free nullifyingKey (P1 brief S1, lab book
    // decision 4) so the nullifier is deterministic per (owner, note): the
    // commitment already binds ownerField through npk, so the spender cannot
    // re-choose the nullifier to spend the same owned note twice.
    nullifierHashes[i] = Poseidon(2);
    nullifierHashes[i].inputs[0] <== ownerField;
    nullifierHashes[i].inputs[1] <== leavesIndices[i];
    nullifiers[i] === nullifierHashes[i].out;
  }

  // 2. Process each output note
  component outCommHashes[M];
  for (var j = 0; j < M; j++) {
    // commitment = Poseidon(npkOut, token, valueOut)
    outCommHashes[j] = Poseidon(3);
    outCommHashes[j].inputs[0] <== npkOut[j];
    outCommHashes[j].inputs[1] <== token;
    outCommHashes[j].inputs[2] <== valueOut[j];
    commitmentsOut[j] === outCommHashes[j].out;
  }

  // 3. Value conservation: sum(inputs) == sum(outputs)
  component valueInRange[N];
  for (var i = 0; i < N; i++) {
    valueInRange[i] = Num2Bits(120);
    valueInRange[i].in <== valueIn[i];
  }
  component valueOutRange[M];
  for (var j = 0; j < M; j++) {
    valueOutRange[j] = Num2Bits(120);
    valueOutRange[j].in <== valueOut[j];
  }

  signal sumIn;
  signal sumOut;
  var accIn = 0;
  var accOut = 0;
  for (var i = 0; i < N; i++) {
    accIn += valueIn[i];
  }
  for (var j = 0; j < M; j++) {
    accOut += valueOut[j];
  }
  sumIn <== accIn;
  sumOut <== accOut;
  sumIn === sumOut;

  // 4. boundParamsHash is otherwise a public input used in zero
  // constraints (Finding 3, docs/SECURITY_REVIEW.md: it is a pass-through
  // value, recomputed and checked independently on-chain by
  // PrivacyPool._boundParamsHash). An unconstrained public input has an
  // all-zero R1CS coefficient, so the SAME proof would verify against ANY
  // substituted boundParamsHash — letting an attacker resubmit someone
  // else's valid proof paired with a different boundParams struct
  // (different minGasPrice, chainID, adaptContract, unshield type, ...)
  // and have it still pass (guarded by tests/check-owned-public-inputs.js:
  // every public input must appear in at least one constraint). A hash
  // essentially never outputs exactly 0 (circomlib's IsZero forces it
  // here), so this is a free sanity check for any honest witness while
  // giving boundParamsHash a real, nonzero R1CS coefficient through
  // IsZero's internal arithmetic (`inv <-- in != 0 ? 1/in : 0`,
  // `out <== 1 - in*inv`) — pinning any proof to this exact value.
  component boundParamsHashNonZero = IsZero();
  boundParamsHashNonZero.in <== boundParamsHash;
  boundParamsHashNonZero.out === 0;
}

// Entry points are in src/main/ — one file per circuit shape.
