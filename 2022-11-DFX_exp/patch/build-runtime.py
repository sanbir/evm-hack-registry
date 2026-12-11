#!/usr/bin/env python3
"""Build the patched DFX Curve runtime for test/DFX_patch.sol.

The XIDR/USDC DFX Curve pool 0x46161158b1947d9149e066d6d31af1283b2d377c is
verified on Etherscan, but the Playground bundle has no contractSources entry for
it (Etherscan flags the address as a proxy and points at the linked `Curves`
library 0x17af88...), so this patch is forge-only and the runtime is built here
instead of by build-poc-patch.mjs.

Steps:
  1. fetch the pool's verified standard-JSON input from Etherscan
     (needs ETHERSCAN_API_KEY; read-only getsourcecode call),
  2. compile it unchanged with solc 0.8.13 (optimizer 200 runs, the verified
     linked-library addresses), fill in the immutables (NoDelegateCall.original,
     MerkleProver.merkleRoot) from the deployed code, and check the result equals
     the deployed runtime in anvil_state.json byte for byte up to the CBOR
     metadata trailer (the deployed metadata hash differs; the executable code
     does not),
  3. swap in patch/src/contracts/Curve.sol, compile again with the same settings,
     carry the same immutable values over,
  4. write patch/runtime/<address>.hex and patch/fix.diff.

Usage (from the PoC folder):
  ETHERSCAN_API_KEY=... python3 patch/build-runtime.py
  SOLC=/path/to/solc-0.8.13 overrides the default svm location.
"""
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

ADDR = "0x46161158b1947d9149e066d6d31af1283b2d377c"
FILE = "contracts/Curve.sol"
NAME = "Curve"
HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)

solc = os.environ.get("SOLC") or next(
    (p for p in (
        os.path.expanduser("~/Library/Application Support/svm/0.8.13/solc-0.8.13"),
        os.path.expanduser("~/.svm/0.8.13/solc-0.8.13"),
    ) if os.path.exists(p)),
    None,
)
if not solc:
    sys.exit("solc 0.8.13 not found; set SOLC=/path/to/solc-0.8.13")
key = os.environ.get("ETHERSCAN_API_KEY")
if not key:
    sys.exit("set ETHERSCAN_API_KEY (Etherscan V2, read-only getsourcecode)")

url = ("https://api.etherscan.io/v2/api?chainid=1&module=contract&action=getsourcecode"
       f"&address={ADDR}&apikey={key}")
res = json.load(urllib.request.urlopen(url))["result"][0]
src = res["SourceCode"]
inp = json.loads(src[1:-1] if src.startswith("{{") else src)
inp["settings"]["outputSelection"] = {
    FILE: {NAME: ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}
}

state = json.load(open(os.path.join(POC, "anvil_state.json")))["accounts"]
onchain = next(v["code"] for k, v in state.items() if k.lower() == ADDR)[2:].lower()


def compile_runtime(content):
    i = json.loads(json.dumps(inp))
    i["sources"][FILE]["content"] = content
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(i),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    dbc = out["contracts"][FILE][NAME]["evm"]["deployedBytecode"]
    return dbc["object"].lower(), dbc.get("immutableReferences", {})


def immutable_values(code, refs):
    """id -> 32-byte value read from the deployed code at the first reference."""
    vals = {}
    for k, locs in refs.items():
        s, n = locs[0]["start"], locs[0]["length"]
        vals[k] = onchain[2 * s:2 * (s + n)]
    return vals


def fill(code, refs, vals):
    b = list(code)
    for k, locs in refs.items():
        for loc in locs:
            s, n = loc["start"], loc["length"]
            b[2 * s:2 * (s + n)] = list(vals[k])
    return "".join(b)


original = inp["sources"][FILE]["content"]
code0, refs0 = compile_runtime(original)
vals = immutable_values(onchain, refs0)
rebuilt = fill(code0, refs0, vals)
# The deployed code differs from the recompiled one only in the CBOR metadata
# trailer (its IPFS source hash) and two trailing zero bytes; the executable part
# must match byte for byte.
meta = 2 * int(rebuilt[-4:], 16) + 4
exe = len(rebuilt) - meta
if rebuilt[:exe] != onchain[:exe] or onchain[len(rebuilt):].strip("0"):
    sys.exit("the verified source does not recompile to the deployed runtime")
print(f"original source reproduces the deployed runtime: {exe // 2} executable bytes identical, "
      f"{len(refs0)} immutables carried"
      + ("" if rebuilt == onchain else " (only the CBOR metadata hash / trailing zero bytes differ)"))

patched_path = os.path.join(HERE, "src", FILE)
patched = open(patched_path, newline="").read()
code1, refs1 = compile_runtime(patched)
# Immutable ids are AST node ids; the extra modifier invocation in Curve.sol (the
# first source unit) shifts them, so pair the immutables by declaration order.
ids0 = sorted(refs0, key=int)
ids1 = sorted(refs1, key=int)
if len(ids0) != len(ids1) or any(len(refs0[a]) != len(refs1[b]) for a, b in zip(ids0, ids1)):
    sys.exit("patched contract has a different set of immutables")
runtime = fill(code1, refs1, {b: vals[a] for a, b in zip(ids0, ids1)})
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", f"{ADDR}.hex"), "w") as f:
    f.write("0x" + runtime + "\n")
print(f"wrote patch/runtime/{ADDR}.hex ({len(runtime) // 2} bytes)")

with tempfile.NamedTemporaryFile("w", suffix=".sol", delete=False, newline="") as t:
    t.write(original)
d = subprocess.run(["diff", "-U3", "--label", f"a/{FILE}", "--label", f"b/{FILE}", t.name, patched_path],
                   capture_output=True, text=True)
os.unlink(t.name)
with open(os.path.join(HERE, "fix.diff"), "w") as f:
    f.write(d.stdout)
print("wrote patch/fix.diff")
