#!/usr/bin/env node
/**
 * Runs the repository's circuit acceptance probes under tests/ and judges
 * each one — the probes themselves print real observations (a real circom2
 * compile, a real snarkjs groth16 proof, a real verify; see
 * .claude/doctrine/testing.md) but deliberately assert nothing themselves,
 * so `npm test` needs its own pass/fail judgment against the invariant each
 * probe is meant to demonstrate (see the matching clause in each
 * contracts/specs/derived-*.spec.json).
 *
 * Invoked by scripts/test.sh. Prints one line per check and a summary;
 * exits 1 if any check fails or if zero checks ran.
 */

const { execFileSync } = require("child_process");
const path = require("path");

const ROOT = path.join(__dirname, "..");

const results = [];

function record(name, fn) {
  try {
    fn();
    results.push({ name, ok: true });
    console.log(`  ok   ${name}`);
  } catch (err) {
    results.push({ name, ok: false, err });
    console.log(`  FAIL ${name}: ${err.message}`);
  }
}

function assertEqual(actual, expected, label) {
  if (actual !== expected) {
    throw new Error(
      `${label}: expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`,
    );
  }
}

function assertPositiveInt(actual, label) {
  if (!Number.isInteger(actual) || actual <= 0) {
    throw new Error(
      `${label}: expected a positive integer, got ${JSON.stringify(actual)}`,
    );
  }
}

function runNode(args) {
  return execFileSync(process.execPath, args, { cwd: ROOT, encoding: "utf-8" });
}

function runNodeAllowFailure(args) {
  try {
    return { out: runNode(args), code: 0 };
  } catch (err) {
    return {
      out: err.stdout || "",
      code: typeof err.status === "number" ? err.status : 1,
    };
  }
}

function lastJson(output) {
  const lines = output.trim().split("\n").filter(Boolean);
  if (lines.length === 0) {
    throw new Error("probe printed no output");
  }
  return JSON.parse(lines[lines.length - 1]);
}

// --- Ledger (contracts/specs/derived-arx-799.spec.json) ---

record(
  "ledger: vectors (valid move / conservation / commitment binding)",
  () => {
    const obs = lastJson(runNode(["tests/ledger-test.js", "vectors"]));
    assertEqual(obs.valid_move_verifies, true, "valid_move_verifies");
    assertEqual(
      obs.conservation_violation_rejected,
      true,
      "conservation_violation_rejected",
    );
    assertEqual(
      obs.commitment_mismatch_rejected,
      true,
      "commitment_mismatch_rejected",
    );
  },
);

record("ledger: compile (r1cs exists, positive constraint count)", () => {
  const obs = lastJson(runNode(["tests/ledger-test.js", "compile"]));
  assertEqual(obs.main_ledger_r1cs_exists, true, "main_ledger_r1cs_exists");
  assertPositiveInt(obs.r1cs_constraints, "r1cs_constraints");
});

record("ledger: lint (zero circomspect findings)", () => {
  const obs = lastJson(runNode(["tests/ledger-test.js", "lint"]));
  assertEqual(obs.lint_problems, 0, "lint_problems");
});

// --- Battleship (contracts/specs/derived-arx-ab0.spec.json) ---

record("battleship: hit/miss/lying-defender, compile, lint", () => {
  const obs = lastJson(runNode(["tests/battleship-test.js"]));
  assertEqual(obs.hit_verifies, true, "hit_verifies");
  assertEqual(obs.miss_verifies, true, "miss_verifies");
  assertEqual(obs.lying_defender_rejected, true, "lying_defender_rejected");
  assertEqual(obs.battleship_r1cs_exists, true, "battleship_r1cs_exists");
  assertPositiveInt(obs.r1cs_constraints, "r1cs_constraints");
  assertEqual(obs.lint_problems, 0, "lint_problems");
});

// --- Owned Transact shapes (contracts/specs/derived-arx-aa4.spec.json,
// derived-arx-213.spec.json: every N+M+3 public-signal shape across the
// full 8x4 matrix — N=1..8 nullifiers by M=1..4 commitments, 32 shapes —
// behaves the same, not just the three arx-aa4 covered) ---

const OWNED_SHAPES = [];
for (let n = 1; n <= 8; n++) {
  for (let m = 1; m <= 4; m++) {
    OWNED_SHAPES.push(`${n}x${m}`);
  }
}

for (const shape of OWNED_SHAPES) {
  const shapeArg = `transact-owned-${shape}`;

  record(
    `owned-proof ${shapeArg}: base case verifies, npk/nullifier match JS Poseidon`,
    () => {
      const obs = lastJson(
        runNode([
          "tests/owned-proof.js",
          "--shape",
          shapeArg,
          "--case",
          "base",
        ]),
      );
      assertEqual(obs.verified, true, "verified");
      assertEqual(obs.npk_matches_js_poseidon, true, "npk_matches_js_poseidon");
      assertEqual(
        obs.nullifier_matches_js_poseidon,
        true,
        "nullifier_matches_js_poseidon",
      );
    },
  );

  record(`owned-proof ${shapeArg}: different owner gives different npk`, () => {
    const obs = lastJson(
      runNode([
        "tests/owned-proof.js",
        "--shape",
        shapeArg,
        "--case",
        "different-owner",
      ]),
    );
    assertEqual(obs.npk_differs, true, "npk_differs");
  });

  record(
    `owned-proof ${shapeArg}: tampered ownerField fails verification`,
    () => {
      const obs = lastJson(
        runNode([
          "tests/owned-proof.js",
          "--shape",
          shapeArg,
          "--case",
          "tamper-ownerfield",
        ]),
      );
      assertEqual(obs.genuine_verified, true, "genuine_verified");
      assertEqual(obs.tampered_verified, false, "tampered_verified");
    },
  );

  record(
    `owned-proof ${shapeArg}: boundParamsHash=0 is rejected at witness generation (TransactOwned.circom §4)`,
    () => {
      const obs = lastJson(
        runNode([
          "tests/owned-proof.js",
          "--shape",
          shapeArg,
          "--case",
          "zero-boundparamshash",
        ]),
      );
      assertEqual(obs.rejected, true, "rejected");
    },
  );
}

record("owned shapes: no EdDSA signature check", () => {
  const obs = lastJson(runNode(["tests/check-owned-no-eddsa.js"]));
  assertEqual(obs.eddsa_checks_found, 0, "eddsa_checks_found");
});

record("owned shapes: every public input is constrained", () => {
  const obs = lastJson(runNode(["tests/check-owned-public-inputs.js"]));
  assertEqual(
    obs.unconstrained_public_inputs,
    0,
    "unconstrained_public_inputs",
  );
});

record(
  "owned shapes: public signal layout is exactly N+M+3, zero outputs",
  () => {
    const obs = lastJson(
      runNode(["tests/check-owned-public-signal-layout.js"]),
    );
    assertEqual(obs.mismatched_shapes.length, 0, "mismatched_shapes");
  },
);

// --- Differential tests against captured reference vectors ---
// diff-test.js judges itself (it exits 1 if any fixture fails); parse its
// per-fixture SUMMARY lines into individual named checks here so one
// broken fixture reports by name instead of collapsing into one opaque
// "diff-test failed" line.

{
  const { out } = runNodeAllowFailure(["tests/diff-test.js"]);
  const fixtureLine = /^ {2}(\u2713|\u2717) (\S+) \(([^)]+)\)/;
  const fixtures = out
    .split("\n")
    .map((line) => fixtureLine.exec(line))
    .filter(Boolean);

  if (fixtures.length === 0) {
    record("diff-test: fixtures ran", () => {
      throw new Error(
        `no fixture results parsed from diff-test.js output:\n${out}`,
      );
    });
  } else {
    for (const [, mark, name, shape] of fixtures) {
      record(
        `diff-test ${name} (${shape}): public signals match, proof verifies`,
        () => {
          if (mark !== "\u2713") {
            throw new Error(`diff-test reported ${name} (${shape}) as failed`);
          }
        },
      );
    }
  }
}

// --- Summary ---

const failed = results.filter((r) => !r.ok);
console.log("");
console.log(
  `${results.length} checks, ${results.length - failed.length} passed, ${failed.length} failed`,
);

if (results.length === 0) {
  console.error("No checks ran.");
  process.exit(1);
}
if (failed.length > 0) {
  process.exit(1);
}
