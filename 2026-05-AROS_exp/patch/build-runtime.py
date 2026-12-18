#!/usr/bin/env python3
"""Offline recompile of patch/runtime/<impl>.hex.

The Playground overlay is built by scripts/build-poc-patch.mjs, which writes the runtime the
forge test etches. This script is the same compile from the saved standard-JSON input: it checks
the verified source reproduces the deployed runtime and can rebuild the patched hex. Do not run
it after build-poc-patch.mjs if you need the Playground and Foundry to keep sharing one file;
re-run the builder instead. The target is the UUPS implementation
0xD948279f89bd3198d9E81f4Bf3A44eA558225c68 behind the AROS proxy. The script:

  1. compiles the verified standard-JSON input (patch/verified/AROS.standard-input.json, as
     returned by the explorer's getsourcecode: solc 0.8.31, optimizer 200 runs, evm paris),
  2. checks that it reproduces the deployed runtime in anvil_state.json (every byte except the
     CBOR metadata hash, with the one immutable, UUPSUpgradeable.__self, taken from chain),
  3. compiles the same input with contracts/AROS.sol replaced by patch/src/contracts/AROS.sol,
     carries the immutable over from the deployed code and writes patch/runtime/<impl>.hex,
     which test/AROS_patch.sol etches over the implementation.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.31]
(`forge build --use 0.8.31` installs that compiler into the svm folder below.)
"""
import json, os, subprocess, sys

IMPL = "0xd948279f89bd3198d9e81f4bf3a44ea558225c68"
FILE = "contracts/AROS.sol"
NAME = "AROS"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.31/solc-0.8.31")
CBOR = "a2646970667358221220"  # start of the trailing metadata (ipfs hash + solc version)


def compile_runtime(inp):
    inp = json.loads(json.dumps(inp))
    inp["settings"]["outputSelection"] = {
        FILE: {NAME: ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    d = out["contracts"][FILE][NAME]["evm"]["deployedBytecode"]
    refs = [r for rs in d.get("immutableReferences", {}).values() for r in rs]
    return d["object"], refs


def code_only(h):
    return h[: h.rfind(CBOR)]


inp = json.load(open(os.path.join(HERE, "verified", "AROS.standard-input.json"), encoding="utf-8"))
state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == IMPL)[2:]

orig, orig_refs = compile_runtime(inp)
if len(orig_refs) == 0 or len({r["length"] for r in orig_refs}) != 1:
    sys.exit("expected the single 32-byte immutable UUPSUpgradeable.__self")
value = onchain[orig_refs[0]["start"] * 2:(orig_refs[0]["start"] + 32) * 2]
b = bytearray.fromhex(orig)
for r in orig_refs:
    b[r["start"]:r["start"] + r["length"]] = bytes.fromhex(value)
if code_only(b.hex()) != code_only(onchain):
    sys.exit("verified source does not reproduce the deployed runtime")
print(f"verified {FILE} reproduces the deployed runtime (metadata hash excluded); __self = 0x{value[-40:]}")

inp["sources"][FILE]["content"] = open(os.path.join(HERE, "src", FILE), newline="", encoding="utf-8").read()
patched, refs = compile_runtime(inp)
p = bytearray.fromhex(patched)
for r in refs:
    p[r["start"]:r["start"] + r["length"]] = bytes.fromhex(value)
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", IMPL + ".hex"), "w") as f:
    f.write("0x" + p.hex() + "\n")
print(f"wrote patch/runtime/{IMPL}.hex ({len(p)} bytes, was {len(onchain) // 2}; immutable slots carried: {len(refs)})")
