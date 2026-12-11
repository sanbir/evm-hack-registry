#!/usr/bin/env python3
"""Build patch/runtime/<vault>.hex for the Reaper Farm (rfUSDC) patch.

The vault's verified Fantom source (ftmscan) is not in the Playground bundle and the
Etherscan V2 API no longer serves chain 250, so build-poc-patch.mjs cannot compile it.
This script does the same job for this one PoC:

  1. compiles the verified source in patch/verified/ (solc 0.8.11, optimizer 200 runs,
     the settings that reproduce the deployed code) and checks that its runtime equals
     the on-chain runtime in ../anvil_state.json, ignoring only the metadata hash and the
     value of the `asset` immutable -> proves patch/verified/ is the deployed code;
  2. compiles the same tree with ReaperVaultV2.sol replaced by patch/src/ReaperVaultV2.sol,
     copies the deployed `asset` immutable into it, and writes the result to
     patch/runtime/0xcda5dea176f2df95082f4dadb96255bdb2bc7c7d.hex.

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
VAULT = "0xcda5dea176f2df95082f4dadb96255bdb2bc7c7d"
OUT = os.path.join(HERE, "runtime", VAULT + ".hex")
META = "a2646970667358221220"  # CBOR metadata marker (ipfs hash)

FOUNDRY_TOML = """[profile.default]
src = 'src'
out = 'out'
libs = []
solc_version = '0.8.11'
optimizer = true
optimizer_runs = 200
evm_version = 'london'
remappings = ['@openzeppelin/=src/@openzeppelin/']
"""


def compile_tree(root, main_override=None):
    shutil.copytree(os.path.join(HERE, "verified"), os.path.join(root, "src"))
    if main_override:
        shutil.copyfile(main_override, os.path.join(root, "src", "ReaperVaultV2.sol"))
    with open(os.path.join(root, "foundry.toml"), "w") as f:
        f.write(FOUNDRY_TOML)
    subprocess.run(["forge", "build", "--offline", "-q"], cwd=root, check=True)
    with open(os.path.join(root, "out", "ReaperVaultV2.sol", "ReaperVaultV2.json")) as f:
        art = json.load(f)
    code = bytes.fromhex(art["deployedBytecode"]["object"][2:])
    refs = [r for rs in art["deployedBytecode"]["immutableReferences"].values() for r in rs]
    return code, refs


def strip_meta(code):
    i = code.hex().rfind(META)
    return code[: i // 2]


def main():
    with open(os.path.join(FOLDER, "anvil_state.json")) as f:
        accounts = json.load(f)["accounts"]
    onchain = bytes.fromhex(next(v["code"] for k, v in accounts.items() if k.lower() == VAULT)[2:])

    with tempfile.TemporaryDirectory() as tmp:
        orig, orig_refs = compile_tree(os.path.join(tmp, "orig"))
        patched, patched_refs = compile_tree(os.path.join(tmp, "patched"), os.path.join(HERE, "src", "ReaperVaultV2.sol"))

    # 1. the verified source must reproduce the deployed runtime
    ref = orig_refs[0]
    asset_word = onchain[ref["start"] : ref["start"] + ref["length"]]
    a = bytearray(strip_meta(orig))
    for r in orig_refs:
        a[r["start"] : r["start"] + r["length"]] = asset_word
    if bytes(a) != strip_meta(onchain):
        sys.exit("verified source does NOT reproduce the on-chain runtime")
    print("verified source reproduces the on-chain runtime (asset = 0x%s)" % asset_word[-20:].hex())

    # 2. patched runtime with the deployed immutable
    p = bytearray(patched)
    for r in patched_refs:
        p[r["start"] : r["start"] + r["length"]] = asset_word
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        f.write("0x" + p.hex() + "\n")
    print("wrote %s (%d bytes)" % (os.path.relpath(OUT, FOLDER), len(p)))


if __name__ == "__main__":
    main()
