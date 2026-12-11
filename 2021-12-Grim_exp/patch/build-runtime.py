#!/usr/bin/env python3
"""Build patch/runtime/<vault>.hex from patch/src/GrimBoostVault.sol (forge-only patch).

GrimBoostVault 0x660184CE8AF80e0B1e5A1172A16168b15f4136bF was verified on FtmScan
(2021-08-31; solc v0.6.12, optimizer on, 200 runs). FtmScan is offline and the
Etherscan V2 API does not serve Fantom, so build-poc-patch.mjs cannot fetch it.
The original source (patch/src/GrimBoostVault.sol with patch/fix.diff reversed)
compiles with these settings to the deployed runtime byte-for-byte, apart from the
CBOR metadata hash.

Usage (from the PoC folder):
  python3 patch/build-runtime.py [path/to/solc-0.6.12]

The only immutable, `approvalDelay`, is filled with the deployed value (86400 s);
constructor code never runs when the runtime is etched over the vault.
"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "src", "GrimBoostVault.sol")
VAULT = "0x660184ce8af80e0b1e5a1172a16168b15f4136bf"
OUT = os.path.join(HERE, "runtime", VAULT + ".hex")
APPROVAL_DELAY = 86400  # GrimBoostVault.approvalDelay() on-chain

solc = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.6.12/solc-0.6.12")
if not os.path.exists(solc):
    alt = os.path.expanduser("~/.svm/0.6.12/solc-0.6.12")
    solc = alt if os.path.exists(alt) else solc

with open(SRC, encoding="utf-8", newline="") as f:
    content = f.read()
inp = {
    "language": "Solidity",
    "sources": {"GrimBoostVault.sol": {"content": content}},
    "settings": {
        "optimizer": {"enabled": True, "runs": 200},
        "outputSelection": {"*": {"GrimBoostVault": [
            "evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}},
    },
}
r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp).encode(), capture_output=True, check=True)
out = json.loads(r.stdout)
errs = [e for e in out.get("errors", []) if e["severity"] == "error"]
if errs:
    sys.exit("\n".join(e["formattedMessage"] for e in errs))
d = out["contracts"]["GrimBoostVault.sol"]["GrimBoostVault"]["evm"]["deployedBytecode"]
code = bytearray.fromhex(d["object"])
refs = [ref for refs in d["immutableReferences"].values() for ref in refs]
assert len(d["immutableReferences"]) == 1 and refs, "expected exactly one immutable (approvalDelay)"
for ref in refs:
    code[ref["start"]:ref["start"] + ref["length"]] = APPROVAL_DELAY.to_bytes(ref["length"], "big")
with open(OUT, "w") as f:
    f.write("0x" + code.hex() + "\n")
print(f"wrote {os.path.relpath(OUT, os.path.dirname(HERE))} ({len(code)} bytes, approvalDelay at {len(refs)} sites)")
