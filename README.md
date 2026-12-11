# Armada Circuits

Zero-knowledge circuits for Armada's shielded privacy pool. These Circom
circuits implement Groth16 proofs over the BN254 curve for nullifying
existing notes and creating new ones inside the pool, with a Poseidon
hash, a binary Merkle tree of depth 16, and two authorization models.

## What's in here

- **`Transact`** — the standard spend circuit. The spender proves they
  know the note's secret and signs the transaction with an EdDSA
  signature over BabyJubJub, so the circuit enforces that the caller
  holds the private key for the note being spent.
- **`TransactOwned`** — a contract-owned variant. Instead of an EdDSA
  signature, the note's public key is derived as
  `Poseidon(ownerField, random)`, where `ownerField` is a public input
  equal to `uint256(uint160(owner))` — the address of the smart
  contract allowed to spend the note. Authorization comes from the
  calling contract's `msg.sender` check at the Solidity layer (for
  example `AdjudicatorSol`), not from a signature inside the circuit.
  This lets a contract hold and spend shielded notes on behalf of its
  own logic, with no EdDSA check in the proof.

Both circuits are parameterized by `(N, M)`: the number of nullifiers
consumed and commitments produced in one proof.

## Circuit shapes

Every shape is compiled as `main_<N>x<M>[_owned].circom`. Plain
`Transact` shapes cover `N` from 1 to 8 and `M` from 1 to 4
(`1x1` … `8x4`); `TransactOwned` shapes cover the same 32-shape matrix,
suffixed `_owned` (`1x1_owned` … `8x4_owned`).

Three owned shapes back specific on-chain flows:

- **`1x1_owned`** — channel deposits, where a contract receives one
  input note and produces one output note it owns.
- **`1x2_owned`** — two-output split settlements, where a contract
  splits one owned note into two.
- **`2x1_owned`** — deposit merges, where a contract consolidates two
  owned notes into one.

The remaining owned shapes extend the same pattern across the full
`N`×`M` matrix for larger consolidations and multi-recipient payouts.

## Architecture

- `src/lib/` — reusable Circom primitives (Merkle tree proof, Poseidon,
  EdDSA/BabyJubJub)
- `src/operations/` — the `Transact` and `TransactOwned` templates,
  parameterized by `(N, M)`
- `src/main/` — one entry point per circuit shape
- `docs/` — formal specifications and test vectors
- `scripts/` — compilation, trusted-setup, ceremony, and release tooling
- `tests/` — differential and negative tests

## Dependencies

- **circomlib** (GPL-3.0) — Poseidon, EdDSA, BabyJubJub, comparator
  primitives
- **circom2** v0.2.18 (GPL-3.0 build tool)
- **snarkjs** v0.7.x (GPL-3.0 build tool)

## Proving system

- **Curve**: BN254
- **Protocol**: Groth16
- **Hash**: Poseidon
- **Tree**: binary Merkle tree, depth 16
- **Authorization**: EdDSA over BabyJubJub (`Transact`), or
  `ownerField` set by the calling contract (`TransactOwned`)

## Build, test, and release

```bash
npm install
npm run compile       # compile all circuit shapes (plain + owned)
npm run setup:dev      # generate a dev ptau + zkey (unsafe — testing only)
npm test               # lint, compile, dev setup, and run differential tests
```

To package a release, build the artifacts for each shape (wasm witness
calculator, Groth16 zkey, verification key) and bundle them into a
tarball plus a SHA-256 manifest:

```bash
scripts/release.sh --include-plain
```

This produces `armada-circuits-full-<version>.tar.gz` and a
`manifest.json` covering every built shape — both the 32 owned shapes
and every compiled plain `Transact` shape — each entry keyed by its
shape name (for example `"1x2_owned"`) with the SHA-256 digest of its
`wasm`, `zkey`, and `vkey` files. This is the exact manifest shape
armada-sdk's `verifyArtifactIntegrity` consumes. Omit `--include-plain`
to package only the 32 owned shapes. Pass `--source ceremony` once a
shape's keys come from the real multi-party ceremony rather than the
dev setup; the dev setup is for local testing and CI only and must
never back a deployed verifier.

## Live demo

A working end-to-end walkthrough of the shielded pool, from deposit
through a private transfer, is available at
https://afdudley.github.io/armada-laconic/armada-client-option2-e2e-demo.html.

## Security

This repo contains production-intent circuit sources. All changes
require review, differential testing against reference test vectors,
and formal/static analysis before any artifact is used on mainnet.
