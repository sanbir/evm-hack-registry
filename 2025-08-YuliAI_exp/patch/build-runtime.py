#!/usr/bin/env python3
"""Build patch/runtime/<buyback>.hex for the YULIAI buyback (YULIAISWAPV2) patch.

The buyback desk 0x8262325bf1d8c3be83eb99f5a74b8458ebb96282 is not verified on BscScan,
so the Playground bundle has no source for it and build-poc-patch.mjs cannot compile it.
Its source IS verified on Sourcify (exact match, creation and runtime):
https://sourcify.dev/server/v2/contract/56/0x8262325Bf1d8c3bE83EB99f5a74b8458Ebb96282
That source is kept in patch/verified/. This script does the builder's job for this PoC:

  1. compiles patch/verified/ with the Sourcify settings (solc 0.8.26, optimizer 1000
     runs, evm cancun) and checks that the runtime equals the on-chain runtime in
     ../anvil_state.json, ignoring only the CBOR metadata hash -> proves patch/verified/
     is the deployed code (the contract has no immutables);
  2. compiles the same tree with contracts/YULIAI_SWAP_V2.sol replaced by
     patch/src/contracts/YULIAI_SWAP_V2.sol and writes the runtime to
     patch/runtime/0x8262325bf1d8c3be83eb99f5a74b8458ebb96282.hex.

Usage (from anywhere; needs forge on PATH):  python3 patch/build-runtime.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
BUYBACK = "0x8262325bf1d8c3be83eb99f5a74b8458ebb96282"
MAIN = os.path.join("contracts", "YULIAI_SWAP_V2.sol")
OUT = os.path.join(HERE, "runtime", BUYBACK + ".hex")
META = "a2646970667358221220"  # CBOR metadata marker (ipfs hash)

FOUNDRY_TOML = """[profile.default]
src = 'src'
out = 'out'
libs = []
solc_version = '0.8.26'
optimizer = true
optimizer_runs = 1000
evm_version = 'cancun'
remappings = ['@openzeppelin/=src/@openzeppelin/']
"""


def compile_tree(root, main_override=None):
    shutil.copytree(os.path.join(HERE, "verified"), os.path.join(root, "src"))
    if main_override:
        shutil.copyfile(main_override, os.path.join(root, "src", MAIN))
    with open(os.path.join(root, "foundry.toml"), "w") as f:
        f.write(FOUNDRY_TOML)
    subprocess.run(["forge", "build", "--offline", "-q"], cwd=root, check=True)
    with open(os.path.join(root, "out", "YULIAI_SWAP_V2.sol", "YULIAISWAPV2.json")) as f:
        art = json.load(f)
    if art["deployedBytecode"].get("immutableReferences"):
        sys.exit("unexpected immutables in YULIAISWAPV2")
    return bytes.fromhex(art["deployedBytecode"]["object"][2:])


def strip_meta(code):
    i = code.hex().rfind(META)
    if i < 0 or i % 2:
        sys.exit("no metadata marker in runtime")
    return code[: i // 2]


def main():
    with open(os.path.join(FOLDER, "anvil_state.json")) as f:
        accounts = json.load(f)["accounts"]
    onchain = bytes.fromhex(next(v["code"] for k, v in accounts.items() if k.lower() == BUYBACK)[2:])

    with tempfile.TemporaryDirectory() as tmp:
        orig = compile_tree(os.path.join(tmp, "orig"))
        patched = compile_tree(os.path.join(tmp, "patched"), os.path.join(HERE, "src", MAIN))

    # 1. the verified source must reproduce the deployed runtime
    if strip_meta(orig) != strip_meta(onchain):
        sys.exit("verified source does NOT reproduce the on-chain runtime")
    print("verified source reproduces the on-chain runtime (%d bytes, metadata hash aside)" % len(onchain))

    # 2. patched runtime
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        f.write("0x" + patched.hex() + "\n")
    print("wrote %s (%d bytes, was %d)" % (os.path.relpath(OUT, FOLDER), len(patched), len(onchain)))


if __name__ == "__main__":
    main()
