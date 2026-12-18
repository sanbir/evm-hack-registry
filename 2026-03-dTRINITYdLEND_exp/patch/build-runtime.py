#!/usr/bin/env python3
"""Build the patched FlashLoanLogic runtime for test/dTRINITYdLEND_patch.sol.

dLEND's flash-loan code lives in the external library FlashLoanLogic at
0x8d369c2f439de8475e095940b081e067859b7688, which L2Pool delegatecalls. This script:

  1. fetches the library's verified standard-JSON input from Etherscan (V2 API,
     ETHERSCAN_API_KEY from the environment),
  2. compiles it unchanged with solc 0.8.22 and the verified settings, and checks the
     result is byte-identical to the runtime in anvil_state.json (the code the PoC runs),
  3. replaces FlashLoanLogic.sol with patch/src/... (dTRINITY's own fix), compiles
     again, and writes patch/runtime/<address>.hex,
  4. optionally (--compare-deployed) compares that runtime with the fixed library
     dTRINITY deployed at 0xc203e16f3cebc860f6cd3e71e1fb01e2a77ba141, ignoring only the
     library's self-address and the CBOR metadata tail.

A library's runtime starts with PUSH20 <its own address> (written by the deploy code;
it guards against direct state-changing calls). solc leaves that slot as zeros, so it
is filled with the address the patched code is etched over.

Usage (from the PoC folder):
  ETHERSCAN_API_KEY=... python3 patch/build-runtime.py [--compare-deployed]
  SOLC=/path/to/solc-0.8.22 overrides the solc binary.
"""
import json
import os
import re
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)
LIB = "0x8d369c2f439de8475e095940b081e067859b7688"
FIXED_DEPLOYED = "0xc203e16f3cebc860f6cd3e71e1fb01e2a77ba141"
FILE = "contracts/dlend/core/protocol/libraries/logic/FlashLoanLogic.sol"
NAME = "FlashLoanLogic"
BORROW_LOGIC = "0x81036951050a25cf6f0501ff3f981e3ed3b72786"  # settings.libraries in the verified input
# solc link placeholder: "__$" + keccak256("<file>:BorrowLogic")[:34 hex] + "$__"
BORROW_LOGIC_PLACEHOLDER = "__$0b64eb7cc793b2002583f81b0fcbabe9c1$__"


def solc_path():
    if os.environ.get("SOLC"):
        return os.environ["SOLC"]
    for p in (
        os.path.expanduser("~/.svm/0.8.22/solc-0.8.22"),
        os.path.expanduser("~/Library/Application Support/svm/0.8.22/solc-0.8.22"),
    ):
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.22 not found; set SOLC")


def etherscan(params):
    key = os.environ.get("ETHERSCAN_API_KEY")
    if not key:
        sys.exit("set ETHERSCAN_API_KEY")
    url = "https://api.etherscan.io/v2/api?chainid=1&" + "&".join(f"{k}={v}" for k, v in params.items()) + f"&apikey={key}"
    with urllib.request.urlopen(url, timeout=60) as r:
        return json.load(r)


def verified_input():
    res = etherscan({"module": "contract", "action": "getsourcecode", "address": LIB})["result"][0]
    sc = res["SourceCode"]
    if sc.startswith("{{"):
        sc = sc[1:-1]
    return json.loads(sc)


def compile_runtime(std_input):
    std = dict(std_input)
    std["language"] = "Solidity"
    std["settings"] = dict(std["settings"])
    std["settings"]["outputSelection"] = {"*": {"*": ["evm.deployedBytecode.object"]}}
    # The on-chain runtime was compiled without a libraries setting and linked afterwards
    # (with the setting, only the metadata hash differs); do the same.
    std["settings"].pop("libraries", None)
    out = subprocess.run([solc_path(), "--standard-json"], input=json.dumps(std), capture_output=True, text=True, check=True)
    j = json.loads(out.stdout)
    errs = [e for e in j.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(e["formattedMessage"] for e in errs))
    code = j["contracts"][FILE][NAME]["evm"]["deployedBytecode"]["object"]
    # Link BorrowLogic to the address the verified settings give.
    placeholders = set(re.findall(r"__\$[0-9a-f]{34}\$__", code))
    if placeholders != {BORROW_LOGIC_PLACEHOLDER}:
        sys.exit(f"unexpected link references: {placeholders}")
    code = code.replace(BORROW_LOGIC_PLACEHOLDER, BORROW_LOGIC[2:])
    # PUSH20 <self address>: solc emits 0x73 followed by 20 zero bytes
    assert code.startswith("73" + "00" * 20), "unexpected library prologue"
    return "73" + LIB[2:] + code[42:]


def strip_meta(code):
    n = int(code[-4:], 16)  # CBOR length in the last 2 bytes
    return code[: -(n + 2) * 2]


def main():
    std = verified_input()
    state = json.load(open(os.path.join(POC, "anvil_state.json")))
    onchain = state["accounts"][LIB]["code"].lower().removeprefix("0x")

    original = compile_runtime(std)
    if original != onchain:
        sys.exit("FAIL: the verified source does not recompile to the on-chain runtime")
    print(f"original: recompiles byte-identical to the runtime at {LIB} ({len(onchain) // 2} bytes)")

    patched_src = open(os.path.join(HERE, "src", FILE), encoding="utf-8").read()
    std["sources"] = dict(std["sources"])
    std["sources"][FILE] = {"content": patched_src}
    patched = compile_runtime(std)
    out = os.path.join(HERE, "runtime", f"{LIB}.hex")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w") as f:
        f.write("0x" + patched + "\n")
    print(f"patched: {len(patched) // 2} bytes -> {os.path.relpath(out, POC)}")

    if "--compare-deployed" in sys.argv:
        dep = etherscan({"module": "proxy", "action": "eth_getCode", "address": FIXED_DEPLOYED, "tag": "latest"})["result"]
        dep = dep.lower().removeprefix("0x")
        dep = "73" + LIB[2:] + dep[42:]
        same = strip_meta(dep) == strip_meta(patched)
        print(f"deployed fix {FIXED_DEPLOYED}: {'MATCH' if same else 'DIFFERENT'} (ignoring self-address and metadata)")
        if not same:
            sys.exit(1)


if __name__ == "__main__":
    main()
