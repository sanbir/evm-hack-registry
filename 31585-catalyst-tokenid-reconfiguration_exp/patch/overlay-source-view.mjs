// Run from the site root right after `node scripts/build-poc-patch.mjs 31585-catalyst-tokenid-reconfiguration`:
//   node <registry>/31585-catalyst-tokenid-reconfiguration_exp/patch/overlay-source-view.mjs
// The vulnerable bundle has no source view for the Vulnerable contract that Exploit CREATEs, and the
// builder only re-maps existing views, so this adds the patched Vulnerable view (same buildPcToLine helper,
// same patched forge artifact) to the overlay so the fix locator can land on the require in configure().
import fs from "node:fs"; import path from "node:path";
const SITE = "/Users/alex/RustroverProjects/drafts/crypto-training/crypto-training";
const { buildPcToLine } = await import(SITE + "/scripts/lib/solidity-sourcemap.mjs");
const hackDir = "/Users/alex/RustroverProjects/audits/evm-hack-registry/31585-catalyst-tokenid-reconfiguration_exp";
const slug = "31585-catalyst-tokenid-reconfiguration";
const ADDR = "0x5ed5132788c08c31afa8a3467b2daeb72912d87f";
const patchedRel = "patch/src/test/31585-catalyst-tokenid-reconfiguration.sol";
const baseKey = "test/31585-catalyst-tokenid-reconfiguration.sol";
const fileBase = path.basename(patchedRel);
let artPath;
const walk = (d) => { for (const e of fs.readdirSync(d, { withFileTypes: true })) { const p = path.join(d, e.name);
  if (e.isDirectory()) { if (e.name !== "build-info") walk(p); }
  else if (e.name === "Vulnerable.json" && path.basename(d) === fileBase) { const a = JSON.parse(fs.readFileSync(p, "utf8"));
    if (Object.keys(a.metadata?.settings?.compilationTarget || {}).includes(patchedRel)) artPath = p; } } };
walk(path.join(hackDir, "out"));
if (!artPath) throw new Error("patched Vulnerable artifact not found");
const art = JSON.parse(fs.readFileSync(artPath, "utf8"));
let idMap = {};
const bi = path.join(hackDir, "out", "build-info");
for (const f of fs.readdirSync(bi)) { if (!f.endsWith(".json")) continue; const j = JSON.parse(fs.readFileSync(path.join(bi, f), "utf8"));
  const m = j.source_id_to_path || {}; if (Object.values(m).some((p) => p === patchedRel)) idMap = m; }
const rd = (rel) => { const a = path.join(hackDir, rel); return fs.existsSync(a) ? fs.readFileSync(a, "utf8") : undefined; };
const ren = (p) => (p === patchedRel ? baseKey : p);
const v = buildPcToLine(art.deployedBytecode.object, art.deployedBytecode.sourceMap, (id) => idMap[String(id)], rd);
const files = {}; for (const [k, s] of Object.entries(v.files)) files[ren(k)] = s;
const pcToLine = {}; for (const [pc, loc] of Object.entries(v.pcToLine)) pcToLine[pc] = { ...loc, file: ren(loc.file) };
const ovPath = path.join(SITE, "public/poc-patch", slug + ".json");
const O = JSON.parse(fs.readFileSync(ovPath, "utf8"));
O.bundle.contractSources = { ...(O.bundle.contractSources || {}), [ADDR]: { contractName: "Vulnerable", primaryFile: baseKey, files, pcToLine,
  matchRuntime: "0x" + art.deployedBytecode.object.replace(/^0x/, "") } };
fs.writeFileSync(ovPath, JSON.stringify(O));
console.log("added Vulnerable view @", ADDR, Object.keys(pcToLine).length, "pcs; files", Object.keys(files));
