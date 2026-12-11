#!/usr/bin/env python3
"""Build patch/runtime/<farm>.hex for this forge-only patch.

The ZABUFarm source is verified on Snowtrace/Routescan but not in the Playground bundle, so
build-poc-patch.mjs cannot build it. This script compiles the verified original
(patch/verified/ZABUFarm.sol) and the patched copy (patch/src/ZABUFarm.sol) with the explorer's
settings (solc 0.6.12, optimizer off), checks that the original reproduces the deployed runtime
in anvil_state.json (all bytes except the CBOR metadata hash), and writes the patched runtime.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.6.12]
"""
import json, os, subprocess, sys

FARM = "0xf61b4f980a1f34b55bbf3b2ef28213efcc6248c4"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.6.12/solc-0.6.12")


def runtime(path):
    src = open(path, newline="").read()
    inp = {"language": "Solidity", "sources": {"ZABUFarm.sol": {"content": src}},
           "settings": {"optimizer": {"enabled": False, "runs": 200},
                        "outputSelection": {"ZABUFarm.sol": {"ZABUFarm": ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"]["ZABUFarm.sol"]["ZABUFarm"]["evm"]["deployedBytecode"]["object"]


def code_only(h):  # drop the trailing CBOR metadata (ipfs hash + solc version)
    return h[: h.rfind("a2646970667358221220")]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == FARM)[2:]
orig = runtime(os.path.join(HERE, "verified", "ZABUFarm.sol"))
if code_only(orig) != code_only(onchain):
    sys.exit("verified source does not reproduce the deployed runtime")
print("verified ZABUFarm.sol reproduces the deployed runtime (metadata hash excluded)")
patched = runtime(os.path.join(HERE, "src", "ZABUFarm.sol"))
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", FARM + ".hex"), "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote patch/runtime/{FARM}.hex ({len(patched) // 2} bytes)")
