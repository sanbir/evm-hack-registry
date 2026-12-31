#!/usr/bin/env python3
"""Build patch/runtime/<Swaps library>.hex and patch/fix.diff for this forge-only patch.

The vulnerable code is the external library `Swaps` at 0x3e24458059c4a06d82c9dfc4880f00194718754c
(Polygon), which the FXPool 0x6156f030b877344470bac075a708d7e27602cc17 delegatecalls for
originSwap / targetSwap. Neither is verified on Polygonscan or Sourcify, so the Playground bundle
has no source view for them and build-poc-patch.mjs cannot build an overlay.

The source is public in the protocol's own repository, https://github.com/xave-finance/amm-v1
(MIT). patch/original/ holds the ten files `Swaps` compiles from, taken unchanged from commit
915cdcd (2021-09-09, the day the library was deployed) plus the two OpenZeppelin 3.3.0 files it
imports (the version pinned in the repository's yarn.lock).

This script
  1. compiles patch/original/ with the repository's settings (solc 0.7.3, optimizer 200 runs) and
     checks that the result is the deployed runtime in anvil_state.json byte for byte, metadata
     hash included. The only bytes the compiler cannot know are the 20 bytes of the library's own
     address in its call guard (`PUSH20 <address>`), which a library writes into its code when it
     is deployed; they are filled in here;
  2. swaps in the patched Swaps.sol from patch/src/, compiles it the same way and writes the
     runtime that test/XaveFinanceFXPool_patch.sol etches over the library;
  3. writes patch/fix.diff.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.7.3]
"""
import json
import os
import subprocess
import sys

LIB = "0x3e24458059c4a06d82c9dfc4880f00194718754c"
MAIN = "contracts/Swaps.sol"
NAME = "Swaps"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.7.3/solc-0.7.3")


def sources(override=None):
    base = os.path.join(HERE, "original")
    out = {}
    for d, _, files in os.walk(base):
        for f in files:
            p = os.path.join(d, f)
            out[os.path.relpath(p, base)] = {"content": open(p, newline="").read()}
    if override:
        out[MAIN] = {"content": open(override, newline="").read()}
    return out


def runtime(srcs):
    inp = {"language": "Solidity", "sources": srcs,
           "settings": {"optimizer": {"enabled": True, "runs": 200},
                        "outputSelection": {MAIN: {NAME: ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    code = out["contracts"][MAIN][NAME]["evm"]["deployedBytecode"]["object"]
    # A library's runtime starts with PUSH20 <its own address> (zero until deployment).
    if not code.startswith("73" + "00" * 20 + "30"):
        sys.exit("unexpected library prologue")
    return "73" + LIB[2:] + code[42:]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == LIB)[2:].lower()
orig = runtime(sources())
if orig != onchain:
    sys.exit("patch/original does not reproduce the deployed Swaps runtime")
print(f"patch/original reproduces the deployed Swaps runtime ({len(orig) // 2} bytes, metadata hash included)")

patched = runtime(sources(os.path.join(HERE, "src", MAIN)))
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", LIB + ".hex"), "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote patch/runtime/{LIB}.hex ({len(patched) // 2} bytes)")

diff = subprocess.run(["diff", "-U3", "--label", "a/" + MAIN, "--label", "b/" + MAIN,
                       os.path.join(HERE, "original", MAIN), os.path.join(HERE, "src", MAIN)],
                      capture_output=True, text=True).stdout
with open(os.path.join(HERE, "fix.diff"), "w") as f:
    f.write(diff)
print(f"wrote patch/fix.diff ({sum(1 for l in diff.splitlines() if l[:1] in '+-' and l[:3] not in ('+++', '---'))} changed lines)")
