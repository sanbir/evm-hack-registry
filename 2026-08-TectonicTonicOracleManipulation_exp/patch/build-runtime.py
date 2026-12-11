#!/usr/bin/env python3
"""Build the patched runtime of Tectonic's TectonicOracleAdapter (Cronos 0xD360D8…754A).

The Playground bundle has no source for this contract, but Sourcify has a verified match
(https://sourcify.dev/server/v2/contract/25/0xD360D8cABc1b2e56eCf348BFF00D2Bd9F658754A).
Its source set is copied verbatim into patch/verified/. This script:

  1. compiles patch/verified/ with the verified settings (solc 0.5.16, optimizer 10 runs,
     istanbul) and checks that the runtime equals the code in anvil_state.json, apart from
     the trailing CBOR metadata hash (Sourcify's own match has the same metadata difference);
  2. compiles the same set with patch/src/ overlaid, checks that every pre-existing storage
     slot is unchanged and the new mapping takes the next free slot, and writes
     patch/runtime/0xd360d8cabc1b2e56ecf348bff00d2bd9f658754a.hex for the forge test.

Run from the PoC folder:  python3 patch/build-runtime.py
solc 0.5.16 comes from forge's svm cache (any `forge build` with solc 0.5.16 installs it).
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
ADDRESS = "0xd360d8cabc1b2e56ecf348bff00d2bd9f658754a"
TARGET_FILE = "contracts/TectonicOracleAdapter/TectonicOracleAdapter.sol"
TARGET = "TectonicOracleAdapter"
SETTINGS = {"libraries": {}, "optimizer": {"enabled": True, "runs": 10}, "evmVersion": "istanbul"}


def find_solc():
    for d in ("~/Library/Application Support/svm/0.5.16", "~/.svm/0.5.16", "~/.foundry/solc/0.5.16"):
        p = os.path.join(os.path.expanduser(d), "solc-0.5.16")
        if os.path.exists(p):
            return p
    sys.exit("solc 0.5.16 not found (install it with svm, or run any forge build that uses 0.5.16)")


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


def strip_cbor(h):
    n = int(h[-4:], 16)
    return h[: -(n * 2 + 4)]


def slots(layout):
    return [(s["label"], s["slot"], s["offset"]) for s in (layout or {}).get("storage", [])]


def main():
    solc = find_solc()
    verified = read_tree(os.path.join(HERE, "verified"))
    with open(os.path.join(FOLDER, "anvil_state.json")) as fh:
        accounts = json.load(fh)["accounts"]
    onchain = next(v["code"] for k, v in accounts.items() if k.lower() == ADDRESS).lower().removeprefix("0x")

    orig_rt, orig_layout = compile_set(solc, verified)
    if strip_cbor(orig_rt) != strip_cbor(onchain):
        sys.exit("verified source does not reproduce the on-chain runtime")
    print(f"original: {len(onchain) // 2} bytes, matches on-chain code (except the CBOR metadata hash)")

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
