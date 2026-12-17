#!/usr/bin/env python3
"""Build the patched runtime of the BH "Recovery" liquidity manager (BSC 0x8cA7835a…623a).

The Playground bundle has no source for this contract (it was unverified when the PoC was
built, and the explorer key the site uses does not serve BSC), but Sourcify now has a verified
match: https://sourcify.dev/server/v2/contract/56/0x8cA7835aa30b025b38A59309DD1479d2F452623a
(contract `Game` in `Main.sol`, solc 0.8.4, optimizer 200 runs). The file is copied verbatim
into patch/verified/Main.sol. This script:

  1. compiles patch/verified/Main.sol with those settings and checks that the runtime equals the
     code in anvil_state.json, apart from the trailing CBOR metadata hash (Sourcify's own match
     has the same metadata difference; the dump also carries 5 zero bytes after the CBOR block,
     which are ignored);
  2. compiles patch/src/Main.sol with the same settings, checks that every pre-existing storage
     slot is unchanged and the new variables take the next free slots, and writes
     patch/runtime/0x8ca7835aa30b025b38a59309dd1479d2f452623a.hex for the forge test.

Run from the PoC folder:  python3 patch/build-runtime.py
solc 0.8.4 comes from forge's svm cache (any `forge build` with solc 0.8.4 installs it).
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
ADDRESS = "0x8ca7835aa30b025b38a59309dd1479d2f452623a"
TARGET_FILE = "Main.sol"
TARGET = "Game"
SETTINGS = {"libraries": {}, "optimizer": {"enabled": True, "runs": 200}}


def find_solc():
    for d in ("~/Library/Application Support/svm/0.8.4", "~/.svm/0.8.4", "~/.foundry/solc/0.8.4"):
        p = os.path.join(os.path.expanduser(d), "solc-0.8.4")
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.4 not found (install it with svm, or run any forge build that uses 0.8.4)")


def read(path):
    with open(path, newline="") as fh:
        return fh.read()


def compile_one(solc, source):
    inp = {
        "language": "Solidity",
        "sources": {TARGET_FILE: {"content": source}},
        "settings": dict(SETTINGS, outputSelection={TARGET_FILE: {TARGET: ["evm.deployedBytecode.object", "storageLayout"]}}),
    }
    r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True)
    o = json.loads(r.stdout)
    errs = [e["formattedMessage"] for e in o.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    c = o["contracts"][TARGET_FILE][TARGET]
    return c["evm"]["deployedBytecode"]["object"].lower(), c.get("storageLayout")


def strip_cbor(h):
    n = int(h[-4:], 16)
    return h[: -(n * 2 + 4)]


def slots(layout):
    return [(s["label"], s["slot"], s["offset"]) for s in (layout or {}).get("storage", [])]


def main():
    solc = find_solc()
    with open(os.path.join(FOLDER, "anvil_state.json")) as fh:
        accounts = json.load(fh)["accounts"]
    onchain = next(v["code"] for k, v in accounts.items() if k.lower() == ADDRESS).lower().removeprefix("0x")

    orig_rt, orig_layout = compile_one(solc, read(os.path.join(HERE, "verified", TARGET_FILE)))
    body = strip_cbor(orig_rt)
    if not onchain.startswith(orig_rt[: len(body)]) or onchain[len(orig_rt):].strip("0"):
        sys.exit("verified source does not reproduce the on-chain runtime")
    print(f"original: {len(orig_rt) // 2} bytes, matches on-chain code (except the CBOR metadata hash)")

    rt, layout = compile_one(solc, read(os.path.join(HERE, "src", TARGET_FILE)))
    old, new = slots(orig_layout), slots(layout)
    if new[: len(old)] != old:
        sys.exit(f"storage layout changed:\n{old}\n{new}")
    print("storage: unchanged slots", len(old), "+ appended", new[len(old):])

    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{ADDRESS}.hex")
    with open(out, "w") as fh:
        fh.write("0x" + rt + "\n")
    print(f"patched: {len(rt) // 2} bytes -> {os.path.relpath(out, FOLDER)}")


if __name__ == "__main__":
    main()
