#!/usr/bin/env python3
"""Build patch/runtime/<lib>.hex for this forge-only patch.

The vulnerable math lives in the MetaSwapUtils library that the MetaSwap logic
0xf642f2a626a8b732619606c493abfc2433dd2d35 (behind the EIP-1167 clone
0xd0fbf0a224563d5ffc8a57e4fda6ae080ebcf3d3) delegatecalls. The run uses the library
deployed at LIB below. The Playground bundle has no source view for any of these
contracts, so build-poc-patch.mjs cannot build an overlay.

This script compiles the verified MetaSwap sources (sources/MetaSwap_d0fBF0/, BscScan,
solc 0.6.12, optimizer 10000 runs) and checks that MetaSwapUtils reproduces the library's
deployed runtime in anvil_state.json: every byte except the CBOR metadata hash and the
20-byte library call-protection address (filled with the library's own address at deploy
time). It then compiles the patched copy patch/src/contracts/meta/MetaSwapUtils.sol with
the same settings, writes that address back in, and writes patch/runtime/<lib>.hex,
which the Foundry test etches over the library.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.6.12]
"""
import json, os, subprocess, sys

LIB = "0x91d1dbe983fbcbbac198d5310f1d0c249bb54e65"
MAIN = "contracts/meta/MetaSwapUtils.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC_DIR = os.path.join(ROOT, "sources", "MetaSwap_d0fBF0")
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.6.12/solc-0.6.12")


def source_path(flat):  # sources/MetaSwap_d0fBF0 stores "a/b/C.sol" as "a_b_C.sol"
    if flat.startswith("openzeppelin_contracts-upgradeable_"):
        return "@openzeppelin/contracts-upgradeable/" + flat[len("openzeppelin_contracts-upgradeable_"):].replace("_", "/")
    if flat.startswith("openzeppelin_contracts_"):
        return "@openzeppelin/contracts/" + flat[len("openzeppelin_contracts_"):].replace("_", "/")
    return flat.replace("_", "/")


def runtime(main_override=None):
    sources = {}
    for f in sorted(os.listdir(SRC_DIR)):
        if f.endswith(".sol"):
            sources[source_path(f)] = {"content": open(os.path.join(SRC_DIR, f), newline="").read()}
    if main_override:
        sources[MAIN] = {"content": open(main_override, newline="").read()}
    inp = {"language": "Solidity", "sources": sources,
           "settings": {"optimizer": {"enabled": True, "runs": 10000},
                        "outputSelection": {MAIN: {"MetaSwapUtils": ["evm.deployedBytecode.object"]}}}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    return out["contracts"][MAIN]["MetaSwapUtils"]["evm"]["deployedBytecode"]["object"]


def code_only(h):  # drop the trailing CBOR metadata (ipfs hash + solc version)
    return h[: h.rfind("a2646970667358221220")]


def with_address(h, addr):  # library runtime starts with PUSH20 <own address> (call protection)
    assert h.startswith("73") and h[2:42] == "0" * 40, "unexpected library prologue"
    return "73" + addr[2:] + h[42:]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == LIB)[2:].lower()
orig = with_address(runtime(), LIB)
if code_only(orig) != code_only(onchain):
    sys.exit("verified MetaSwapUtils does not reproduce the deployed library runtime")
print("verified MetaSwapUtils.sol reproduces the deployed library runtime (metadata hash excluded)")
patched = with_address(runtime(os.path.join(HERE, "src", MAIN)), LIB)
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", LIB + ".hex"), "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote patch/runtime/{LIB}.hex ({len(patched) // 2} bytes)")
