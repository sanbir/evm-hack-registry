#!/usr/bin/env python3
"""Build patch/runtime/<impl>.hex for this forge-only patch.

The WAL-E Coin proxy 0x67CEa5e25903c3022eBAF99E67e1898f1De6a75E delegatecalls the
RewardsChain implementation IMPL below. RewardsChain is verified on BscScan
(sources/RewardsChain_904D8c/RewardsChain.sol, flat file, solc v0.8.0+commit.c7dfd78e,
optimizer on, 200 runs), but the Playground bundle has no source view for it: its
deployed code carries TWO CBOR metadata trailers (initialize() does
`new DividendDistributor(...)`, so DividendDistributor's whole creation code, with its
own metadata, is embedded in RewardsChain's runtime), and the site's bytecode matcher
strips only one. So build-poc-patch.mjs cannot build a Playground overlay.

This script compiles the verified source with those settings and checks that it
reproduces IMPL's runtime in anvil_state.json byte for byte once every CBOR metadata
block (ipfs hash + solc version) is masked (the fork state's copy also ends with 4 zero
bytes past the code, which never execute). It then compiles the patched copy
patch/src/RewardsChain.sol with the same settings and writes patch/runtime/<impl>.hex,
which the Foundry test etches over IMPL.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.0]
"""
import json, os, re, subprocess, sys

IMPL = "0x904d8c8ac825b70ce893cfdb133899d21e10e8b7"
KEY = "RewardsChain.sol"  # the Etherscan file key of the flat verified source
NAME = "RewardsChain"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ORIGINAL = os.path.join(ROOT, "sources", "RewardsChain_904D8c", "RewardsChain.sol")
PATCHED = os.path.join(HERE, "src", "RewardsChain.sol")
OUT = os.path.join(HERE, "runtime", IMPL + ".hex")
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.0/solc-0.8.0")

# a2 64 'ipfs' 58 22 <34-byte multihash> 64 'solc' 43 <3-byte version> 00 33
CBOR = re.compile(r"a2646970667358221220[0-9a-f]{64}64736f6c6343[0-9a-f]{6}0033")


def runtime(path):
    inp = {"language": "Solidity",
           "sources": {KEY: {"content": open(path, newline="").read()}},
           "settings": {"optimizer": {"enabled": True, "runs": 200},
                        "outputSelection": {KEY: {NAME: ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"][KEY][NAME]["evm"]["deployedBytecode"]["object"].lower()


def masked(h):
    return CBOR.sub("<metadata>", h)


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
accounts = {k.lower(): v for k, v in state["accounts"].items()}
deployed = accounts[IMPL]["code"].lower().removeprefix("0x")

original = runtime(ORIGINAL)
n_meta = len(CBOR.findall(deployed))
# The deployed code in the fork state ends with 4 zero bytes after the last metadata
# block; they sit past the end of the compiled code and are never executed.
end = [m.end() for m in CBOR.finditer(deployed)][-1]
pad = len(deployed) - end
if masked(original) != masked(deployed[:end]) or deployed[end:].strip("0"):
    sys.exit("verified RewardsChain does not reproduce the deployed runtime of " + IMPL)
print(f"verified RewardsChain reproduces {IMPL} ({len(original) // 2} bytes, "
      f"{n_meta} metadata blocks masked, {pad // 2} trailing zero bytes on chain)")

patched = runtime(PATCHED)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote {os.path.relpath(OUT, ROOT)} ({len(patched) // 2} bytes)")
