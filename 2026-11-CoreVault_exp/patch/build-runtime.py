#!/usr/bin/env python3
"""Build patch/runtime/<lib>.hex for this forge-only patch.

CoreVault's accounting prices come from the external library OracleLib, deployed at
0xb5ecba5212b0298de25537b817de9da870ab77de and linked into CoreVault and its logic facet
(both DELEGATECALL its public functions, so the library reads and writes CoreVault's
storage). The library address itself is not verified on BscScan, but OracleLib.sol is part
of the verified standard-JSON input of the logic facet 0x11d9df62e9c2919cbe583387473c36d0b894fe21
(patch/verified/CoreVaultLogicFacet.standard-input.json, as returned by the explorer's
getsourcecode: solc 0.8.24, via-IR, optimizer 200 runs, evm cancun). This script:

  1. compiles OracleLib from that input, unchanged, and checks that it reproduces the
     deployed library runtime in anvil_state.json byte for byte (metadata hash included);
     the only bytes filled in are the library's own address, which a via-IR library keeps
     as an immutable (written by the deploy code; it guards against direct state-changing
     calls),
  2. compiles the same input with src/core/OracleLib.sol replaced by
     patch/src/src/core/OracleLib.sol, fills in the same address and writes
     patch/runtime/<lib>.hex, which test/CoreVault_patch.sol etches over the library.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.24]
(`forge build --use 0.8.24` installs that compiler into the svm folder below.)
"""
import json, os, subprocess, sys

LIB = "0xb5ecba5212b0298de25537b817de9da870ab77de"
FILE = "src/core/OracleLib.sol"
NAME = "OracleLib"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.24/solc-0.8.24")


def compile_runtime(inp):
    inp = json.loads(json.dumps(inp))
    # The facet's input links OracleLib/YieldMath into the facet through `settings.libraries`.
    # OracleLib has no link references of its own and was compiled without that setting (with
    # it, only the CBOR metadata hash differs), so drop it.
    inp["settings"].pop("libraries", None)
    inp["settings"]["outputSelection"] = {
        FILE: {NAME: ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    d = out["contracts"][FILE][NAME]["evm"]["deployedBytecode"]
    refs = [r for rs in d.get("immutableReferences", {}).values() for r in rs]
    return d["object"], refs


def fill_self(code_hex, refs):
    if not refs or any(r["length"] != 32 for r in refs):
        sys.exit("expected the library's 32-byte self-address immutable")
    b = bytearray.fromhex(code_hex)
    word = bytes.fromhex(LIB[2:].rjust(64, "0"))
    for r in refs:
        b[r["start"]:r["start"] + 32] = word
    return b.hex()


inp = json.load(open(os.path.join(HERE, "verified", "CoreVaultLogicFacet.standard-input.json"), encoding="utf-8"))
state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
onchain = next(v["code"] for k, v in state["accounts"].items() if k.lower() == LIB)[2:].lower()

orig, orig_refs = compile_runtime(inp)
if fill_self(orig, orig_refs) != onchain:
    sys.exit("verified OracleLib.sol does not reproduce the deployed library runtime")
print(f"verified {FILE} reproduces the deployed OracleLib runtime at {LIB} byte for byte "
      f"(self-address immutable filled at {len(orig_refs)} place(s))")

inp["sources"][FILE]["content"] = open(os.path.join(HERE, "src", FILE), newline="", encoding="utf-8").read()
patched, refs = compile_runtime(inp)
p = fill_self(patched, refs)
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", LIB + ".hex"), "w") as f:
    f.write("0x" + p + "\n")
print(f"wrote patch/runtime/{LIB}.hex ({len(p) // 2} bytes, was {len(onchain) // 2})")
