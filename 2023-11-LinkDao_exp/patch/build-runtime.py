#!/usr/bin/env python3
"""Build the patched runtime of the LinkDao LKD/USDT pair (BSC 0x6524a5Fd3FEc179Db3b3C1d21F700Da7aBE6B0de).

The pair itself is not verified on BscScan, so the Playground bundle has no source for it. Its
code is the LinkdaoDexPair contract of the verified LinkdaoDexFactory
(https://bscscan.com/address/0x717D0A192F4C5F9Bc8A2D45b01D696Dab2bD1b7A#code), which deploys
every pair from `type(LinkdaoDexPair).creationCode`. That verified source set is copied verbatim
into patch/verified/. This script:

  1. compiles patch/verified/ with the verified settings (solc 0.8.20, optimizer 200 runs,
     paris) and checks that the LinkdaoDexPair runtime equals the pair's code in
     anvil_state.json byte for byte, metadata hash included (the anvil dump pads the code
     with trailing zero bytes; only zero padding is allowed after the compiled runtime);
  2. compiles the same set with patch/src/ overlaid, checks that the storage layout is
     unchanged, and writes patch/runtime/0x6524a5fd3fec179db3b3c1d21f700da7abe6b0de.hex for
     the forge test.

Run from the PoC folder:  python3 patch/build-runtime.py
solc 0.8.20 comes from forge's svm cache (any `forge build` with solc 0.8.20 installs it).
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
ADDRESS = "0x6524a5fd3fec179db3b3c1d21f700da7abe6b0de"
TARGET_FILE = "contracts/LinkdaoDexPair.sol"
TARGET = "LinkdaoDexPair"
SETTINGS = {"libraries": {}, "optimizer": {"enabled": True, "runs": 200}, "evmVersion": "paris"}


def find_solc():
    for d in ("~/Library/Application Support/svm/0.8.20", "~/.svm/0.8.20", "~/.foundry/solc/0.8.20"):
        p = os.path.join(os.path.expanduser(d), "solc-0.8.20")
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.20 not found (install it with svm, or run any forge build that uses 0.8.20)")


def read_tree(root):
    out = {}
    for dp, _, files in os.walk(root):
        for f in files:
            if f.endswith(".sol"):
                full = os.path.join(dp, f)
                with open(full, newline="") as fh:
                    out[os.path.relpath(full, root).replace(os.sep, "/")] = fh.read()
    return out


def compile_set(solc, sources):
    inp = {
        "language": "Solidity",
        "sources": {k: {"content": v} for k, v in sources.items()},
        "settings": dict(SETTINGS, outputSelection={TARGET_FILE: {TARGET: ["evm.deployedBytecode.object", "storageLayout"]}}),
    }
    r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True)
    o = json.loads(r.stdout)
    errs = [e["formattedMessage"] for e in o.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    c = o["contracts"][TARGET_FILE][TARGET]
    return c["evm"]["deployedBytecode"]["object"].lower(), c.get("storageLayout")


def slots(layout):
    return [(s["label"], s["slot"], s["offset"], s["type"]) for s in (layout or {}).get("storage", [])]


def main():
    solc = find_solc()
    verified = read_tree(os.path.join(HERE, "verified"))
    with open(os.path.join(FOLDER, "anvil_state.json")) as fh:
        accounts = json.load(fh)["accounts"]
    onchain = next(v["code"] for k, v in accounts.items() if k.lower() == ADDRESS).lower().removeprefix("0x")

    orig_rt, orig_layout = compile_set(solc, verified)
    padding = onchain[len(orig_rt):]
    if not onchain.startswith(orig_rt) or set(padding) - {"0"}:
        sys.exit("verified LinkdaoDexPair does not reproduce the pair's on-chain runtime")
    print(f"original: {len(orig_rt) // 2} bytes, identical to the pair's on-chain code (dump adds {len(padding) // 2} zero byte(s) of padding)")

    patched_sources = dict(verified)
    patched_sources.update(read_tree(os.path.join(HERE, "src")))
    rt, layout = compile_set(solc, patched_sources)
    if slots(layout) != slots(orig_layout):
        sys.exit(f"storage layout changed:\n{slots(orig_layout)}\n{slots(layout)}")
    print(f"storage: unchanged ({len(slots(layout))} variables)")

    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{ADDRESS}.hex")
    with open(out, "w") as fh:
        fh.write("0x" + rt + "\n")
    print(f"patched: {len(rt) // 2} bytes -> {os.path.relpath(out, FOLDER)}")


if __name__ == "__main__":
    main()
