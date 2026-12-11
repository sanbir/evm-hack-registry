#!/usr/bin/env node
// Build patch/runtime/<impl>.hex for the More Markets / Ankr FlowStakingPool patch (forge-only).
//
// Ankr's FlowStakingPool (proxy 0xFE8189A3...287a) delegates to the implementation
// 0x213A1525C30b86B9668a0c98fD177b3d3aF1f5A6. Its source is verified on Blockscout
// (Flow EVM, chain 747) and kept in ../sources/FlowStakingPool_213A15, but the
// Playground bundle has no source for it, so build-poc-patch.mjs cannot build an overlay.
// This script does the same job for the forge test:
//   1. compiles the verified sources with the declared settings (solc 0.8.16,
//      optimizer 200 runs) and checks the result reproduces the implementation's
//      runtime in anvil_state.json (metadata trailer excluded);
//   2. compiles the same sources with
//      patch/src/@ankr.com/contracts/earn/extension/ReferralLiquidTokenStakingPool.sol swapped in, with the settings that matched, and writes the patched runtime;
//   3. writes patch/fix.diff.
//
// Usage (from this PoC folder):
//   node patch/build-runtime.mjs <path to the crypto-training site checkout>
// It uses the site's scripts/lib/compile-verified.mjs (solc-js, downloads 0.8.16 on demand).

import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath, pathToFileURL } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const POC = path.resolve(HERE, "..");
const SITE = process.argv[2] || process.env.CRYPTO_TRAINING_ROOT;
if (!SITE) {
  console.error("usage: node patch/build-runtime.mjs <crypto-training site root>");
  process.exit(2);
}
const { compileAndMatch, compileWithSettings } = await import(
  pathToFileURL(path.join(path.resolve(SITE), "scripts", "lib", "compile-verified.mjs")).href
);

const IMPL = "0x213a1525c30b86b9668a0c98fd177b3d3af1f5a6";
const SRC_DIR = path.join(POC, "sources", "FlowStakingPool_213A15");
const PATCHED_KEY = "@ankr.com/contracts/earn/extension/ReferralLiquidTokenStakingPool.sol";
const ORIG_FILE = "ankr.com_contracts_earn_extension_ReferralLiquidTokenStakingPool.sol";
const CONTRACT = "FlowStakingPool";

// Blockscout flattens import paths into file names with "_" separators.
const keyFor = (f) => {
  if (f.startsWith("ankr.com_")) return "@" + f.replace(/_/g, "/");
  if (f.startsWith("openzeppelin_")) return "@" + f.replace(/_/g, "/");
  if (f.startsWith("solidity_")) return f.replace(/_/g, "/");
  throw new Error(`unmapped source file ${f}`);
};
const sources = {};
for (const f of fs.readdirSync(SRC_DIR)) {
  if (!f.endsWith(".sol")) continue;
  sources[keyFor(f)] = fs.readFileSync(path.join(SRC_DIR, f), "utf8");
}
if (!sources[PATCHED_KEY]) throw new Error(`missing ${PATCHED_KEY}`);

const state = JSON.parse(fs.readFileSync(path.join(POC, "anvil_state.json"), "utf8"));
const acct = Object.entries(state.accounts).find(([a]) => a.toLowerCase() === IMPL)?.[1];
if (!acct?.code) throw new Error(`no code for ${IMPL} in anvil_state.json`);

const match = await compileAndMatch({
  version: "v0.8.16+commit.07a7930e",
  optimizer: true,
  runs: 200,
  sources,
  contractName: CONTRACT,
  onchainCodeHex: acct.code
});
if (!match) throw new Error(`verified sources do not reproduce the on-chain ${CONTRACT} runtime`);
console.log(`original sources reproduce ${IMPL} (evmVersion ${match.evmVersion}, viaIR ${match.viaIR})`);

const patchedSrc = fs.readFileSync(path.join(HERE, "src", PATCHED_KEY), "utf8");
const patched = await compileWithSettings({
  version: "v0.8.16+commit.07a7930e",
  settings: match.settings,
  sources: { ...sources, [PATCHED_KEY]: patchedSrc },
  contractName: CONTRACT
});
if (Object.keys(patched.immutableReferences).length) throw new Error("unexpected immutables");
fs.mkdirSync(path.join(HERE, "runtime"), { recursive: true });
const out = path.join(HERE, "runtime", `${IMPL}.hex`);
fs.writeFileSync(out, "0x" + patched.deployedObject + "\n");
console.log(`wrote ${path.relative(POC, out)} (${patched.deployedObject.length / 2} bytes)`);

const d = spawnSync(
  "diff",
  ["-U3", "--label", `a/${PATCHED_KEY}`, "--label", `b/${PATCHED_KEY}`,
    path.join(SRC_DIR, ORIG_FILE), path.join(HERE, "src", PATCHED_KEY)],
  { encoding: "utf8" }
);
fs.writeFileSync(path.join(HERE, "fix.diff"), d.stdout);
console.log("wrote patch/fix.diff");
