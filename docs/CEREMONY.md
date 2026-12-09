# Armada Circuits — Phase-2 Ceremony for the Owned Transact Shapes

This document covers the Phase-2 Groth16 ceremony tooling in
`scripts/ceremony/`, as onboarded to `integrated` for the full 32-shape
owned Transact matrix: every `NxM_owned` shape for `N` = 1..8 nullifiers
by `M` = 1..4 commitments (see
`contracts/specs/derived-arx-213.spec.json`).

The 19 plain shapes' production ceremony lives on a separate branch and is
out of scope here. The owned shapes use the exact same scripts and manifest
format — `scripts/ceremony/lib.sh`'s `DEFAULT_SHAPES` currently lists only
the shapes onboarded so far. Adding the plain shapes later means extending
that list, not building a second ceremony.

## Phase 1: the pinned Powers of Tau

Like the plain shapes, the owned shapes' setup uses the public Hermez
perpetual Powers-of-Tau file at power 17
(`powersOfTau28_hez_final_17.ptau`, 131072 constraints — the largest owned
shape, `8x4_owned`, has ~87.7k), pinned by sha256 in
`scripts/ceremony/lib.sh`. `scripts/ceremony/fetch-ptau.sh` downloads and
checksums it into `build/ptau/` (gitignored).

The pinned file is served from `https://circom.info/powersOfTau28_hez_final_17.ptau`
(the snarkjs-documented host). An earlier mirror
(`storage.googleapis.com/zkevm/ptau/...`, with an S3 fallback at
`hermez.s3-eu-west-1.amazonaws.com/...`) stopped serving anonymous reads;
`circom.info` is confirmed reachable and byte-for-byte matches the pinned
`PTAU_SHA256`.

## Running the ceremony for the owned shapes

```bash
npm ci && npm run compile
scripts/ceremony/fetch-ptau.sh
CEREMONY_DIR=<a dir outside the real ceremony state> \
  scripts/ceremony/init.sh --announce-height <H>
CEREMONY_ENTROPY="..." scripts/ceremony/contribute.sh 1x2_owned <handle>
scripts/ceremony/verify.sh --all
```

`CEREMONY_DIR` defaults to the committed `ceremony/` directory, which does
not exist on `integrated` yet. The real, public, multi-party ceremony for
these shapes (contributor PRs per `ceremony/<shape>/NNNN-<handle>.md`, as
the plain shapes' ceremony does) is a follow-up, not part of this change —
what this repo state proves is that the tooling and every shape's Phase-2
setup, contribution, and verification mechanics work end to end against
the real pinned ptau.

## Proving the mechanism: `scripts/ceremony/check_owned.py`

`scripts/ceremony/check_owned.py` is the acceptance probe for the owned
ceremony (originally pebble arx-a36, extended to the full 32-shape matrix
by arx-213 / w1-circuits-owned-shapes). Each mode drives the real
`scripts/ceremony/*.sh` tooling end to end — setup, one coordinator
contribution, `snarkjs zkey verify`, verification-key export, and a real
proof against the contributed key — inside a fresh dry-run directory under
`.scratch/` (gitignored, recreated each run). It never reads or writes the
real `ceremony/` directory, and never commits a zkey (zkeys and ptau files
are gitignored repo-wide).

```bash
python3 scripts/ceremony/check_owned.py contributions
python3 scripts/ceremony/check_owned.py manifest
python3 scripts/ceremony/check_owned.py zkey-verify
python3 scripts/ceremony/check_owned.py verifying-keys
python3 scripts/ceremony/check_owned.py prove-verify transact-owned-1x2
python3 scripts/ceremony/check_owned.py ptau-pin
python3 scripts/ceremony/check_owned.py no-secrets-committed
```

Every mode except `no-secrets-committed` needs the real pinned ptau
(fetched automatically via `fetch-ptau.sh` if not already present).

## Cutting the release

`scripts/release.sh` packages each shape's wasm witness calculator, Groth16
zkey, and verification key into a release tarball plus a SHA-256 manifest
keyed by shape (`armada-sdk`'s `ArtifactManifest`/`shapeKey()` format —
e.g. `"1x2_owned": {"wasm": "...", "zkey": "...", "vkey": "..."}`):

```bash
# Dev setup (scripts/setup-dev.sh output) — local testing only, NEVER mainnet:
npm run compile && npm run setup:dev
bash scripts/release.sh --source dev --version dev-smoke

# Real ceremony (scripts/ceremony/finalize.sh output), once contributions close:
bash scripts/release.sh --source ceremony --version v1
```

Output (never committed — `release/` is gitignored, same convention as
`build/` and the real ceremony zkeys):

- `release/<version>/<shape>/{main_<shape>.wasm, final.zkey, vkey.json}`
- `release/<version>/manifest.json` — the integrity manifest
- `release/armada-circuits-owned-<version>.tar.gz` (+ `.sha256`) — the
  shippable artifact bundle
