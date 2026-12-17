#!/usr/bin/env python3
"""Build the patched runtime of Neutra Finance's Convert (Arbitrum 0xdbd3d6…D54d).

The Playground bundle has no source for this contract (the PoC config's chainId is 1, and the
address has no verified contract on Ethereum), but it is verified on Arbiscan
(https://arbiscan.io/address/0xdbd3d6040f87A9F822839Cb31195Ad25C2D0D54d#code). The Etherscan V2
source set (chain 42161) is copied verbatim into patch/verified/. This script:

  1. compiles patch/verified/ with the verified settings (solc 0.8.11, optimizer 1 run, default
     EVM version, metadata.useLiteralContent) and checks that the runtime equals the code in
     anvil_state.json byte for byte, CBOR metadata included (the stored code carries 15 extra
     zero bytes after the metadata, which no instruction reaches; they are not copied);
  2. compiles the same set with patch/src/ overlaid, checks that every pre-existing storage slot is
     unchanged and the new variable takes the next free slot, and writes
     patch/runtime/0xdbd3d6040f87a9f822839cb31195ad25c2d0d54d.hex for the forge test.

Run from the PoC folder:  python3 patch/build-runtime.py
solc 0.8.11 comes from forge's svm cache (any `forge build` with solc 0.8.11 installs it).
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
ADDRESS = "0xdbd3d6040f87a9f822839cb31195ad25c2d0d54d"
TARGET_FILE = "contracts/Convert.sol"
TARGET = "Convert"
SETTINGS = {"optimizer": {"enabled": True, "runs": 1}, "metadata": {"useLiteralContent": True}, "libraries": {}}


def find_solc():
    for d in ("~/Library/Application Support/svm/0.8.11", "~/.svm/0.8.11", "~/.foundry/solc/0.8.11"):
        p = os.path.join(os.path.expanduser(d), "solc-0.8.11")
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.11 not found (install it with svm, or run any forge build that uses 0.8.11)")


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
    return [(s["label"], s["slot"], s["offset"]) for s in (layout or {}).get("storage", [])]


def main():
    solc = find_solc()
    verified = read_tree(os.path.join(HERE, "verified"))
    with open(os.path.join(FOLDER, "anvil_state.json")) as fh:
        accounts = json.load(fh)["accounts"]
    onchain = next(v["code"] for k, v in accounts.items() if k.lower() == ADDRESS).lower().removeprefix("0x")

    orig_rt, orig_layout = compile_set(solc, verified)
    padding = onchain[len(orig_rt):]
    if not onchain.startswith(orig_rt) or padding.strip("0"):
        sys.exit("verified source does not reproduce the on-chain runtime")
    print(f"original: {len(orig_rt) // 2} bytes, identical to the on-chain code (+{len(padding) // 2} trailing zero bytes)")

    patched_sources = dict(verified)
    patched_sources.update(read_tree(os.path.join(HERE, "src")))
    rt, layout = compile_set(solc, patched_sources)
    old, new = slots(orig_layout), slots(layout)
    if new[: len(old)] != old:
        sys.exit(f"storage layout changed:\n{old}\n{new}")
    print("storage: unchanged slots", old, "+ appended", new[len(old):])

    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{ADDRESS}.hex")
    with open(out, "w") as fh:
        fh.write("0x" + rt + "\n")
    print(f"patched: {len(rt) // 2} bytes -> {os.path.relpath(out, FOLDER)}")


if __name__ == "__main__":
    main()
