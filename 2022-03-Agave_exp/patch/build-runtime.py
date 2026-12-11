#!/usr/bin/env python3
"""Build patch/runtime/<collateral manager>.hex for this forge-only patch.

The vulnerable code is Agave's LendingPoolCollateralManager 0x85b79018c781b499f2878bee14e4e8b5db31ac61
(the LendingPool delegatecalls it for liquidationCall). It is verified on Sourcify (exact match,
https://sourcify.dev/server/v2/contract/100/0x85b79018c781b499f2878bee14e4e8b5db31ac61) but not on
Gnosisscan, so the Playground bundle has no source view for it and build-poc-patch.mjs cannot build it.

This script compiles the verified sources (patch/verified/**, Sourcify's standard-JSON settings:
solc 0.6.12, optimizer 200 runs, evm istanbul) and checks that they reproduce the deployed runtime
in anvil_state.json byte for byte (metadata hash included; the dumped code carries one extra trailing
00 byte). It then swaps in the patched LendingPoolCollateralManager.sol from patch/src/ and writes
the patched runtime, which test/Agave_patch.sol etches over the collateral manager.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.6.12]
"""
import json, os, subprocess, sys

CM = "0x85b79018c781b499f2878bee14e4e8b5db31ac61"
MAIN = "contracts/protocol/lendingpool/LendingPoolCollateralManager.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.6.12/solc-0.6.12")


def sources(override=None):
    base = os.path.join(HERE, "verified")
    out = {}
    for d, _, files in os.walk(base):
        for f in files:
            p = os.path.join(d, f)
            key = os.path.relpath(p, base)
            out[key] = {"content": open(p, newline="").read()}
    if override:
        out[MAIN] = {"content": open(override, newline="").read()}
    return out


def runtime(srcs):
    inp = {"language": "Solidity", "sources": srcs,
           "settings": {"optimizer": {"enabled": True, "runs": 200}, "evmVersion": "istanbul",
                        "metadata": {"bytecodeHash": "ipfs"}, "libraries": {}, "remappings": [],
                        "outputSelection": {MAIN: {"LendingPoolCollateralManager": ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"][MAIN]["LendingPoolCollateralManager"]["evm"]["deployedBytecode"]["object"]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == CM)[2:]
orig = runtime(sources())
if orig != onchain and orig + "00" != onchain:
    sys.exit("verified sources do not reproduce the deployed runtime")
print("verified LendingPoolCollateralManager reproduces the deployed runtime (exact, metadata included)")
patched = runtime(sources(os.path.join(HERE, "src", MAIN)))
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", CM + ".hex"), "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote patch/runtime/{CM}.hex ({len(patched) // 2} bytes)")
