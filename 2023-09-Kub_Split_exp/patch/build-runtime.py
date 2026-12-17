#!/usr/bin/env python3
"""Build patch/runtime/<split>.hex for this forge-only patch.

The vulnerable contract is the Split token SPLIT below. It is verified on BscScan
(sources/Split_c98E18/Split.sol, a single file, solc v0.8.4+commit.c7e474f2, optimizer
200 runs), but the Playground bundle has no contractSources entry for it, so
build-poc-patch.mjs cannot build an overlay.

This script compiles the verified source with those settings and checks that it
reproduces SPLIT's runtime in anvil_state.json: every byte except the trailing CBOR
metadata. Split has no immutables. It then compiles the patched copy patch/src/Split.sol
with the same settings and writes patch/runtime/<split>.hex, which the Foundry test etches
over the token.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.4]
"""
import json, os, subprocess, sys

SPLIT = "0xc98e183d2e975f0567115cb13af893f0e3c0d0bd"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ORIGINAL = os.path.join(ROOT, "sources", "Split_c98E18", "Split.sol")
PATCHED = os.path.join(HERE, "src", "Split.sol")
OUT = os.path.join(HERE, "runtime", SPLIT + ".hex")
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.4/solc-0.8.4")


def runtime(path):
    inp = {"language": "Solidity",
           "sources": {"Split.sol": {"content": open(path, newline="").read()}},
           "settings": {"optimizer": {"enabled": True, "runs": 200},
                        "outputSelection": {"Split.sol": {"Split": [
                            "evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    d = out["contracts"]["Split.sol"]["Split"]["evm"]["deployedBytecode"]
    if d.get("immutableReferences"):
        sys.exit("unexpected immutables in Split")
    return d["object"]


def code_only(h):  # drop the trailing CBOR metadata (ipfs hash + solc version)
    return h[: h.rfind("a2646970667358221220")]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
accounts = {k.lower(): v for k, v in state["accounts"].items()}
deployed = accounts[SPLIT]["code"].lower().removeprefix("0x")

original = runtime(ORIGINAL)
if code_only(original) != code_only(deployed):
    sys.exit("verified Split does not reproduce the deployed runtime of " + SPLIT)
print(f"verified Split reproduces {SPLIT} ({len(code_only(original)) // 2} bytes before metadata)")

patched = runtime(PATCHED)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote {os.path.relpath(OUT, ROOT)} ({len(patched) // 2} bytes)")
