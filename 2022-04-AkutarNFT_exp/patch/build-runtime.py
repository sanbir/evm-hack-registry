#!/usr/bin/env python3
"""Build patch/runtime/<AkuAuction>.hex for this forge-only patch.

The vulnerable contract is AkuAuction 0xf42c318dbfbaab0eee040279c6a2588fa01a961d, verified on Etherscan
(solc v0.8.13+commit.abaa5c0e, optimizer enabled, 200 runs, default EVM version). patch/verified/AkuAuction.sol
is that verified source, byte for byte (CRLF, no final newline) as the Playground bundle holds it.

This script compiles the verified source and checks that, with the four immutables (project, startingPrice,
startAt, discountRate) copied from the deployed code, it reproduces the deployed runtime in anvil_state.json
byte for byte apart from the CBOR metadata hash at the end (the deployed code was verified from a different
source file name/metadata, so only the IPFS hash differs; the dumped code also carries one extra trailing 00
byte). It then compiles the patched patch/src/AkuAuction.sol with the same
settings, carries the same immutable values over (matched by name) and writes the patched runtime, which
test/AkutarNFT_patch.sol etches over AkuAuction.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.13]
"""
import json, os, subprocess, sys

ADDR = "0xf42c318dbfbaab0eee040279c6a2588fa01a961d"
FILE = "AkuAuction.sol"
NAME = "AkuAuction"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.13/solc-0.8.13")


def compile_(path):
    inp = {"language": "Solidity",
           "sources": {FILE: {"content": open(path, newline="").read()}},
           "settings": {"optimizer": {"enabled": True, "runs": 200},
                        "metadata": {"bytecodeHash": "ipfs"},
                        "outputSelection": {FILE: {NAME: ["evm.deployedBytecode.object",
                                                          "evm.deployedBytecode.immutableReferences"],
                                                   "": ["ast"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    names = {}

    def walk(n):
        if isinstance(n, dict):
            if n.get("nodeType") == "VariableDeclaration" and n.get("mutability") == "immutable":
                names[str(n["id"])] = n["name"]
            for v in n.values():
                walk(v)
        elif isinstance(n, list):
            for v in n:
                walk(v)

    walk(out["sources"][FILE]["ast"])
    bc = out["contracts"][FILE][NAME]["evm"]["deployedBytecode"]
    refs = {names[k]: v for k, v in bc["immutableReferences"].items()}
    return bytearray.fromhex(bc["object"]), refs


def strip_metadata(code):
    code = bytes(code)
    n = int.from_bytes(code[-2:], "big")
    return code[:-(n + 2)]


def fill(code, refs, values):
    for name, spans in refs.items():
        for s in spans:
            code[s["start"]:s["start"] + s["length"]] = values[name]
    return code


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = bytes.fromhex(next(v["code"] for k, v in state["accounts"].items() if k.lower() == ADDR)[2:])

orig, orig_refs = compile_(os.path.join(HERE, "verified", FILE))
values = {name: onchain[s[0]["start"]:s[0]["start"] + s[0]["length"]] for name, s in orig_refs.items()}
deployed = onchain[:-1] if onchain[-1] == 0 else onchain
if strip_metadata(fill(orig, orig_refs, values)) != strip_metadata(deployed):
    sys.exit("verified source does not reproduce the deployed runtime")
print(f"verified {NAME} reproduces the deployed runtime (all code bytes; only the metadata hash differs); "
      f"immutables: {', '.join(sorted(values))}")

patched, patched_refs = compile_(os.path.join(HERE, "src", FILE))
if set(patched_refs) != set(values):
    sys.exit("the patched contract must keep the same immutables")
runtime = fill(patched, patched_refs, values)
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", ADDR + ".hex"), "w") as f:
    f.write("0x" + runtime.hex() + "\n")
print(f"wrote patch/runtime/{ADDR}.hex ({len(runtime)} bytes, was {len(onchain)})")
