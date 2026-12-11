#!/usr/bin/env python3
"""Build the patched runtime of Midas's Curve LP oracle implementation (forge-only patch).

The leaf oracle implementation 0x3803527dcd92ac3e72a0a164db82734daba47fac (behind the
TransparentUpgradeableProxy 0xacf3e1c6f2d6ff12b8aee44413d6834774b3f7a3) is not verified on
Polygonscan. Its source is public in Midas's repository:
  https://github.com/Midas-Protocol/contracts/blob/43381328f7c572558e24b40aa441792e735fa002/contracts/oracles/default/CurveLpTokenPriceOracleNoRegistry.sol
patch/original/ holds that file and its imports. Compiled with solc 0.8.10, optimizer 200 runs,
bytecodeHash "none" (the on-chain code ends in the bare solc-version CBOR `a164736f6c634300080a000a`),
it reproduces the on-chain runtime byte-for-byte; this script checks that first, then compiles the
same tree with patch/src/ overlaid and writes patch/runtime/<address>.hex.

  python3 patch/build-runtime.py        (run from the registry folder 2023-01-Midas_exp)
"""
import glob
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
ADDRESS = "0x3803527dcd92ac3e72a0a164db82734daba47fac"
MAIN = "contracts/oracles/default/CurveLpTokenPriceOracleNoRegistry.sol"
NAME = "CurveLpTokenPriceOracleNoRegistry"


def find_solc():
    cands = glob.glob(os.path.expanduser("~/Library/Application Support/svm/0.8.10/solc-0.8.10")) + glob.glob(
        os.path.expanduser("~/.svm/0.8.10/solc-0.8.10")
    )
    if not cands:
        sys.exit("solc 0.8.10 not found (install it with `svm install 0.8.10` or let forge download it)")
    return cands[0]


def sources(overlay):
    src = {}
    base = os.path.join(HERE, "original")
    for root, _, files in os.walk(base):
        for f in files:
            p = os.path.join(root, f)
            src[os.path.relpath(p, base)] = p
    if overlay:
        base = os.path.join(HERE, "src")
        for root, _, files in os.walk(base):
            for f in files:
                p = os.path.join(root, f)
                src[os.path.relpath(p, base)] = p
    return {k: {"content": open(p, newline="").read()} for k, p in src.items()}


def compile_runtime(solc, overlay):
    inp = {
        "language": "Solidity",
        "sources": sources(overlay),
        "settings": {
            "remappings": ["openzeppelin-contracts-upgradeable/=lib/openzeppelin-contracts-upgradeable/"],
            "optimizer": {"enabled": True, "runs": 200},
            "metadata": {"bytecodeHash": "none"},
            "outputSelection": {"*": {"*": ["evm.deployedBytecode.object"]}},
        },
    }
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"][MAIN][NAME]["evm"]["deployedBytecode"]["object"]


def main():
    solc = find_solc()
    state = json.load(open(os.path.join(FOLDER, "anvil_state.json")))
    onchain = state["accounts"][ADDRESS]["code"].lower().removeprefix("0x")
    original = compile_runtime(solc, overlay=False)
    # the fork dump appends spurious zero bytes after the real code
    if not (onchain.startswith(original) and set(onchain[len(original):]) <= {"0"}):
        sys.exit("original source does NOT reproduce the on-chain runtime")
    print(f"original source reproduces the on-chain runtime of {ADDRESS} ({len(original) // 2} bytes)")
    patched = compile_runtime(solc, overlay=True)
    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{ADDRESS}.hex")
    with open(out, "w") as f:
        f.write("0x" + patched + "\n")
    print(f"wrote patch/runtime/{ADDRESS}.hex ({len(patched) // 2} bytes)")


if __name__ == "__main__":
    main()
