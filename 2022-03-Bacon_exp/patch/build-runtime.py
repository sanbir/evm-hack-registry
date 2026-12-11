#!/usr/bin/env python3
"""Build patch/runtime/<impl>.hex for this forge-only patch.

At the fork block the Bacon pool proxy 0xb8919522331C59f5C16bDfAA6A121a6E03A91F62
delegatecalls the logic contract IMPL below, which has no verified source on Etherscan,
so the Playground bundle has no source view for it and build-poc-patch.mjs cannot build
an overlay. Its source is Pool4.sol: Bacon verified it on Etherscan as part of the Pool8
source set at 0xf53f00f844b381963a47fde3325011566870b31f (the implementation the proxy
was upgraded to after the hack). patch/verified/ holds the Pool4 import closure from that
verified set, byte for byte.

This script compiles Pool4 from patch/verified/ with solc 0.8.4, optimizer off, EVM
istanbul, and checks that it reproduces IMPL's runtime in anvil_state.json: every byte
except the trailing CBOR metadata (ipfs hash). It then compiles the patched copy
patch/src/contracts/PoolCore/Pool4.sol with the same settings and writes
patch/runtime/<impl>.hex, which the Foundry test etches over IMPL.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.4]
"""
import json, os, subprocess, sys

IMPL = "0x781ad73f140815763d9a4d4752daf9203361d07d"
MAIN = "/contracts/PoolCore/Pool4.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VERIFIED = os.path.join(HERE, "verified")
PATCHED = os.path.join(HERE, "src", "contracts", "PoolCore", "Pool4.sol")
OUT = os.path.join(HERE, "runtime", IMPL + ".hex")
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.4/solc-0.8.4")


def source_key(rel):  # the verified set keeps OpenZeppelin under /node_modules/
    return ("/node_modules/" + rel) if rel.startswith("@openzeppelin/") else "/" + rel


def runtime(main_override=None):
    sources = {}
    for d, _, files in os.walk(VERIFIED):
        for f in files:
            if f.endswith(".sol"):
                p = os.path.join(d, f)
                rel = os.path.relpath(p, VERIFIED).replace(os.sep, "/")
                sources[source_key(rel)] = {"content": open(p, newline="").read()}
    if main_override:
        sources[MAIN] = {"content": open(main_override, newline="").read()}
    inp = {"language": "Solidity", "sources": sources,
           "settings": {"optimizer": {"enabled": False, "runs": 200}, "evmVersion": "istanbul",
                        "outputSelection": {MAIN: {"Pool4": ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"][MAIN]["Pool4"]["evm"]["deployedBytecode"]["object"]


def code_only(h):  # drop the trailing CBOR metadata (ipfs hash + solc version)
    return h[: h.rfind("a2646970667358221220")]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
accounts = {k.lower(): v for k, v in state["accounts"].items()}
deployed = accounts[IMPL]["code"].lower().removeprefix("0x")

original = runtime()
if code_only(original) != code_only(deployed):
    sys.exit("verified Pool4 does not reproduce the deployed runtime of " + IMPL)
print(f"verified Pool4 reproduces {IMPL} ({len(code_only(original)) // 2} bytes before metadata)")

patched = runtime(PATCHED)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote {os.path.relpath(OUT, ROOT)} ({len(patched) // 2} bytes)")
