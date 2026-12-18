#!/usr/bin/env python3
"""Compile the patched GMX OrderBook runtime (patch/runtime/<address>.hex).

The verified OrderBook at 0x09f77E8A13De9a35a7231028187e9fD5DB8a2ACB (Arbitrum) reproduces
the on-chain runtime exactly with solc 0.6.12+commit.27d51765, optimizer enabled, runs 1,
default EVM version. This script compiles the same sources (sources/OrderBook_09f77E/,
Etherscan file keys restored from the flattened names) with patch/src/contracts/core/OrderBook.sol
swapped in, using those settings. OrderBook has no immutables, so the compiled runtime is
etched as is.

Usage: python3 patch/build-runtime.py [path-to-solc-0.6.12]
       (default: ~/Library/Application Support/svm/0.6.12/solc-0.6.12, else `solc` on PATH)
"""
import json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ADDRESS = "0x09f77e8a13de9a35a7231028187e9fd5db8a2acb"
SRC_DIR = os.path.join(ROOT, "sources", "OrderBook_09f77E")
PATCHED = {"contracts/core/OrderBook.sol": os.path.join(HERE, "src", "contracts", "core", "OrderBook.sol")}


def solc_path():
    if len(sys.argv) > 1:
        return sys.argv[1]
    svm = os.path.expanduser("~/Library/Application Support/svm/0.6.12/solc-0.6.12")
    for p in (svm, os.path.expanduser("~/.svm/0.6.12/solc-0.6.12")):
        if os.path.exists(p):
            return p
    return shutil.which("solc") or sys.exit("solc 0.6.12 not found")


sources = {}
for name in sorted(os.listdir(SRC_DIR)):
    if not name.endswith(".sol"):
        continue
    key = name[: -len(".sol")].replace("_", "/") + ".sol"  # contracts_core_OrderBook.sol -> contracts/core/OrderBook.sol
    path = PATCHED.get(key, os.path.join(SRC_DIR, name))
    with open(path, encoding="utf-8", newline="") as f:
        sources[key] = {"content": f.read()}

std_in = {
    "language": "Solidity",
    "sources": sources,
    "settings": {
        "optimizer": {"enabled": True, "runs": 1},
        "outputSelection": {"contracts/core/OrderBook.sol": {"OrderBook": ["evm.deployedBytecode.object"]}},
    },
}
out = json.loads(subprocess.run([solc_path(), "--standard-json"], input=json.dumps(std_in), capture_output=True, text=True, check=True).stdout)
errors = [e for e in out.get("errors", []) if e["severity"] == "error"]
if errors:
    sys.exit("\n".join(e["formattedMessage"] for e in errors))
runtime = out["contracts"]["contracts/core/OrderBook.sol"]["OrderBook"]["evm"]["deployedBytecode"]["object"]
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
dest = os.path.join(HERE, "runtime", ADDRESS + ".hex")
with open(dest, "w") as f:
    f.write("0x" + runtime + "\n")
print(f"wrote {os.path.relpath(dest, ROOT)} ({len(runtime) // 2} bytes)")
