#!/usr/bin/env python3
"""Build the patched FlashLoanLogic runtime for MORE Markets (Flow EVM, chain 747).

The Playground bundle has no verified source for this PoC, so build-poc-patch.mjs
cannot compile it (kind "forge-only"). This script does the same job by hand:

1. Downloads the verified standard-JSON input of the deployed FlashLoanLogic
   library 0xbeA39a60a6265D3Fd2E0C0C222f6cc27909Cd17b from Sourcify
   (full match; the same sources are verified on Flowscan).
2. Compiles it unchanged with solc 0.8.10 (optimizer 100000 runs, berlin,
   BorrowLogic linked) and checks that the result equals the runtime in
   anvil_state.json, apart from the CBOR metadata tail.
3. Swaps in patch/src/contracts/protocol/libraries/logic/FlashLoanLogic.sol,
   compiles again with the same settings, writes the library's own address into
   the call-protection PUSH20 (as the deployer does), and saves the result to
   patch/runtime/<address>.hex, which test/MORE_patch.sol etches.

Usage (from the PoC folder):  python3 patch/build-runtime.py
Set SOLC=/path/to/solc-0.8.10 if solc 0.8.10 is not in the svm cache.
"""
import json
import os
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)
LIB = "0xbea39a60a6265d3fd2e0c0c222f6cc27909cd17b"
FILE = "contracts/protocol/libraries/logic/FlashLoanLogic.sol"
NAME = "FlashLoanLogic"
URL = f"https://sourcify.dev/server/v2/contract/747/{LIB}?fields=stdJsonInput"


def find_solc():
    cands = [os.environ.get("SOLC", "")]
    for base in ("~/.svm", "~/Library/Application Support/svm"):
        cands.append(os.path.expanduser(f"{base}/0.8.10/solc-0.8.10"))
    for c in cands:
        if c and os.path.isfile(c):
            return c
    sys.exit("solc 0.8.10 not found; set SOLC=/path/to/solc-0.8.10")


def compile_runtime(solc, std_input):
    inp = json.loads(json.dumps(std_input))
    inp["settings"]["outputSelection"] = {FILE: {NAME: ["evm.deployedBytecode.object"]}}
    out = subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True)
    res = json.loads(out.stdout)
    errs = [e["formattedMessage"] for e in res.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    rt = res["contracts"][FILE][NAME]["evm"]["deployedBytecode"]["object"]
    if not rt.startswith("73" + "00" * 20):
        sys.exit("unexpected library prefix")
    return "73" + LIB[2:] + rt[42:]


def strip_cbor(code):
    return code[: -(int(code[-4:], 16) * 2 + 4)]


def main():
    solc = find_solc()
    std_input = json.load(urllib.request.urlopen(URL, timeout=120))["stdJsonInput"]

    state = json.load(open(os.path.join(POC, "anvil_state.json")))
    onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == LIB)
    onchain = onchain[2:] if onchain.startswith("0x") else onchain

    original = compile_runtime(solc, std_input)
    if strip_cbor(original) != strip_cbor(onchain):
        sys.exit("the verified source does not reproduce the on-chain runtime")
    print(f"original source reproduces the on-chain runtime ({len(onchain) // 2} bytes, CBOR metadata aside)")

    patched_src = open(os.path.join(HERE, "src", FILE), newline="").read()
    std_input["sources"][FILE] = {"content": patched_src}
    patched = compile_runtime(solc, std_input)

    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    dst = os.path.join(HERE, "runtime", f"{LIB}.hex")
    with open(dst, "w") as f:
        f.write("0x" + patched + "\n")
    print(f"wrote {os.path.relpath(dst, POC)} ({len(patched) // 2} bytes)")


if __name__ == "__main__":
    main()
