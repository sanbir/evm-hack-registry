#!/usr/bin/env python3
"""Build patch/runtime/<PoolSAvax>.hex and patch/fix.diff (forge-only patch).

PoolSAvax 0xe5c84C7630A505B6adF69B5594d0Ff7fEDd5F447 (the implementation behind the
Platypus pool proxy 0x4658EA7e9960D6158a261104aAA160cC953bb6ba) is verified on Snowtrace /
the Etherscan V2 API (chain 43114; solc v0.8.9+commit.e5eed63a, optimizer on, 200 runs,
default EVM version). sources/PoolSAvax_e5c84c/ holds the 25 verified files with the
explorer's paths flattened ("contracts/pool/PoolSAvax.sol" -> "contracts_pool_PoolSAvax.sol",
"@openzeppelin/..." -> "openzeppelin_...").

This script
  1. compiles the verified sources and checks that the runtime equals the deployed code
     in anvil_state.json byte for byte, metadata included, after stripping the state
     dump's trailing zero padding;
  2. compiles the same sources with contracts/pool/PoolSAvax.sol replaced by
     patch/src/contracts/pool/PoolSAvax.sol and writes patch/runtime/<impl>.hex, which
     test/Platypus03_patch.sol etches over the implementation;
  3. writes patch/fix.diff.

PoolSAvax has no immutables, so the runtime is used as compiled.

Usage (from the PoC folder):  python3 patch/build-runtime.py [path/to/solc-0.8.9]
"""
import json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)
VERIFIED = os.path.join(POC, "sources", "PoolSAvax_e5c84c")
IMPL = "0xe5c84c7630a505b6adf69b5594d0ff7fedd5f447"
MAIN = "contracts/pool/PoolSAvax.sol"
PATCHED = os.path.join(HERE, "src", MAIN)
OUT = os.path.join(HERE, "runtime", IMPL + ".hex")

solc = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.9/solc-0.8.9")
if not os.path.exists(solc):
    alt = os.path.expanduser("~/.svm/0.8.9/solc-0.8.9")
    solc = alt if os.path.exists(alt) else solc


def read(p):
    with open(p, encoding="utf-8", newline="") as f:
        return f.read()


def key_of(flat):
    # flattened explorer path -> solc source key
    k = flat.replace("_", "/")
    return "@" + k if k.startswith("openzeppelin/") else k


sources = {}
for name in sorted(os.listdir(VERIFIED)):
    if name.endswith(".sol"):
        sources[key_of(name)] = {"content": read(os.path.join(VERIFIED, name))}
assert MAIN in sources and len(sources) == 25, sorted(sources)


def runtime(srcs):
    inp = {
        "language": "Solidity",
        "sources": srcs,
        "settings": {
            "optimizer": {"enabled": True, "runs": 200},
            "metadata": {"useLiteralContent": True},  # as in the explorer's standard-json input
            "outputSelection": {MAIN: {"PoolSAvax": ["evm.deployedBytecode.object",
                                                    "evm.deployedBytecode.immutableReferences"]}},
        },
    }
    r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp).encode(), capture_output=True, check=True)
    out = json.loads(r.stdout)
    errs = [e for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(e["formattedMessage"] for e in errs))
    d = out["contracts"][MAIN]["PoolSAvax"]["evm"]["deployedBytecode"]
    assert not d.get("immutableReferences"), "unexpected immutables"
    return d["object"].lower()


def strip_padding(h):
    # anvil_state.json stores this account's code with 12 trailing zero bytes after the
    # CBOR metadata (whose length is the last 2 bytes of solc's output); drop them
    h = h.lower().removeprefix("0x")
    while h.endswith("00") and not h.endswith("0033"):
        h = h[:-2]
    return h


# 1) verified source == deployed code
state = json.load(open(os.path.join(POC, "anvil_state.json")))
onchain = strip_padding(state["accounts"][IMPL]["code"])
orig = runtime(sources)
if orig != onchain:
    sys.exit("verified PoolSAvax sources do NOT reproduce the deployed runtime")
print(f"verified sources reproduce the deployed runtime byte for byte ({len(orig) // 2} bytes, metadata hash included; "
      f"the state dump adds {(len(state['accounts'][IMPL]['code'].removeprefix('0x')) - len(orig)) // 2} zero bytes of padding)")

# 2) patched source -> runtime
patched_sources = dict(sources)
patched_sources[MAIN] = {"content": read(PATCHED)}
code = runtime(patched_sources)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    f.write("0x" + code + "\n")
print(f"wrote {os.path.relpath(OUT, POC)} ({len(code) // 2} bytes)")

# 3) fix.diff
d = subprocess.run(["diff", "-U3", "--label", "a/" + MAIN, "--label", "b/" + MAIN,
                    os.path.join(VERIFIED, "contracts_pool_PoolSAvax.sol"), PATCHED],
                   capture_output=True, text=True)
with open(os.path.join(HERE, "fix.diff"), "w") as f:
    f.write(d.stdout)
print("wrote patch/fix.diff")
