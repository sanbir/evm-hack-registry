#!/usr/bin/env node
// Builds patch/runtime/0x3f274117f86808d7682bb313fa31a1583c5028aa.hex — the patched SWT
// (MyOFT) runtime that test/unverified_3f27_patch.sol etches over the token.
//
// SWT is verified on Snowtrace/Routescan (contract MyOFT, solc 0.8.20, optimizer 200 runs,
// evm paris) but not on Etherscan's Snowscan, so the Playground bundle has no source view
// for it and the site builder (Etherscan-based) cannot build an overlay. This script does
// the same job by hand:
//   1. fetch the verified standard-JSON input from Routescan;
//   2. compile it and check it reproduces the on-chain runtime in ../anvil_state.json
//      (ignoring the CBOR metadata and the immutable slots);
//   3. compile again with contracts/MyOFT.sol replaced by patch/src/contracts/MyOFT.sol;
//   4. copy the on-chain immutable values (endpoint, decimalConversionRate) into the
//      patched runtime and write it to patch/runtime/<address>.hex.
//
// Needs the `solc` npm package (any version; it downloads soljson v0.8.20) — run it from a
// directory whose node_modules has solc, or with NODE_PATH set:
//   node <this folder>/patch/build-runtime.mjs

import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const ADDRESS = "0x3f274117f86808d7682bb313fa31a1583c5028aa";
const CHAIN_ID = 43114;
const CONTRACT_FILE = "contracts/MyOFT.sol";
const CONTRACT_NAME = "MyOFT";
const SOLC_VERSION = "v0.8.20+commit.a1b79de6";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const FOLDER = path.resolve(HERE, "..");
const require = createRequire(path.join(process.cwd(), "noop.js"));
const solcMod = require("solc");

async function fetchStandardInput() {
  const url =
    `https://api.routescan.io/v2/network/mainnet/evm/${CHAIN_ID}/etherscan/api` +
    `?module=contract&action=getsourcecode&address=${ADDRESS}`;
  const res = await fetch(url);
  const json = await res.json();
  const r = json?.result?.[0];
  if (!r?.SourceCode) throw new Error(`no verified source from Routescan: ${JSON.stringify(json).slice(0, 200)}`);
  if (r.ContractName !== CONTRACT_NAME || r.CompilerVersion !== SOLC_VERSION) throw new Error(`unexpected ${r.ContractName} ${r.CompilerVersion}`);
  return JSON.parse(r.SourceCode.trim().slice(1, -1)); // {{ ... }} → standard JSON
}

const loadSolc = (v) => new Promise((ok, ko) => solcMod.loadRemoteVersion(v, (e, s) => (e ? ko(e) : ok(s))));

function compile(solc, input, sources) {
  const req = {
    language: "Solidity",
    sources: Object.fromEntries(Object.entries(sources).map(([k, v]) => [k, { content: v }])),
    settings: {
      ...input.settings,
      outputSelection: { [CONTRACT_FILE]: { [CONTRACT_NAME]: ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"], "": ["ast"] }, "*": { "": ["ast"] } }
    }
  };
  const out = JSON.parse(solc.compile(JSON.stringify(req)));
  const errs = (out.errors || []).filter((e) => e.severity === "error");
  if (errs.length) throw new Error(errs.map((e) => e.formattedMessage).join("\n"));
  const c = out.contracts[CONTRACT_FILE][CONTRACT_NAME];
  // immutable AST id → variable name
  const names = {};
  const walk = (n) => {
    if (!n || typeof n !== "object") return;
    if (n.nodeType === "VariableDeclaration" && n.mutability === "immutable") names[n.id] = n.name;
    for (const v of Object.values(n)) if (v && typeof v === "object") Array.isArray(v) ? v.forEach(walk) : walk(v);
  };
  for (const s of Object.values(out.sources)) walk(s.ast);
  return { code: Buffer.from(c.evm.deployedBytecode.object, "hex"), refs: c.evm.deployedBytecode.immutableReferences || {}, names };
}

const metaLen = (buf) => buf.readUInt16BE(buf.length - 2) + 2;
function masked(buf, refs) {
  const b = Buffer.from(buf);
  for (const rs of Object.values(refs)) for (const { start, length } of rs) b.fill(0, start, start + length);
  return b.subarray(0, b.length - metaLen(b));
}

const state = JSON.parse(fs.readFileSync(path.join(FOLDER, "anvil_state.json"), "utf8"));
let onchain = Buffer.from(state.accounts[ADDRESS].code.replace(/^0x/, ""), "hex");
// the state dump pads some runtimes with trailing zero (STOP) bytes; drop them so the
// CBOR metadata length (last two bytes) can be read
while (onchain.length && onchain[onchain.length - 1] === 0) onchain = onchain.subarray(0, onchain.length - 1);

const input = await fetchStandardInput();
const solc = await loadSolc(SOLC_VERSION);
const sources = Object.fromEntries(Object.entries(input.sources).map(([k, v]) => [k, v.content]));
const orig = compile(solc, input, sources);
if (!masked(orig.code, orig.refs).equals(masked(onchain, orig.refs))) throw new Error("verified source does NOT reproduce the on-chain runtime");
console.log(`original source reproduces the on-chain runtime (${onchain.length} bytes, metadata + immutables aside)`);

const patchedSrc = fs.readFileSync(path.join(HERE, "src", CONTRACT_FILE), "utf8");
if (patchedSrc === sources[CONTRACT_FILE]) throw new Error("patched copy is identical to the original");
const patched = compile(solc, input, { ...sources, [CONTRACT_FILE]: patchedSrc });

// carry the on-chain immutable values over, matched by name
const values = {};
for (const [id, rs] of Object.entries(orig.refs)) values[orig.names[id]] = onchain.subarray(rs[0].start, rs[0].start + rs[0].length);
const out = Buffer.from(patched.code);
let carried = 0;
for (const [id, rs] of Object.entries(patched.refs)) {
  const v = values[patched.names[id]];
  if (!v) throw new Error(`immutable ${patched.names[id]} is new in the patched contract`);
  for (const { start, length } of rs) (v.copy(out, start, 0, length), carried++);
}
fs.mkdirSync(path.join(HERE, "runtime"), { recursive: true });
const file = path.join(HERE, "runtime", `${ADDRESS}.hex`);
fs.writeFileSync(file, "0x" + out.toString("hex") + "\n");
console.log(`wrote ${path.relative(FOLDER, file)}: ${out.length} bytes, ${carried} immutable slots carried (${Object.keys(values).join(", ")})`);
