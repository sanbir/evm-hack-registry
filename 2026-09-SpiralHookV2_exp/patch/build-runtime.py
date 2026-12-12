#!/usr/bin/env python3
"""Build patch/runtime/<hook>.hex: the patched SpiralHookV2 runtime that test/SpiralHookV2_patch.sol etches.

Why this script exists (this patch is forge-only, there is no Playground overlay): the verified
source's standard-json settings link the external library under the wrong file key
("contracts/canonical_v2/SpiralHookV2.sol" instead of the file that defines SpiralLibV2), so a
plain recompile leaves the `__$...$__` library placeholder in the runtime and never matches the
deployed code (the Playground bundle has no source view for the hook either). Linked to the
deployed SpiralLibV2 (0x64fa317a...), the ORIGINAL source reproduces the deployed runtime
byte-for-byte apart from the CBOR metadata hash. This script asserts that, compiles the patched
copy with the very same settings, checks that the storage layout only grows at the end, and
carries the four immutables (poolManager, spiral, owner, feeCollector) over from the deployed code.

Inputs (all in this folder): sources/SpiralHookV2_172557/ (the verified sources, flattened names),
patch/src/contracts/canonical_v2/{SpiralHookV2,SpiralStateV2}.sol, anvil_state.json (deployed code).
Needs solc 0.8.26 (native): pass its path as argv[1] or set SOLC; default is the svm install path.

    python3 patch/build-runtime.py [path/to/solc-0.8.26]
"""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
HOOK = "0x1725577dc9b1ee2d95db49c2193226471594aacc"
LIB = "64fa317a701ffdf19c34f8bcd58241aef343ff20"  # SpiralLibV2 (verified, linked on-chain)
MAIN = "contracts/canonical_v2/SpiralHookV2.sol"
PATCHED = ["contracts/canonical_v2/SpiralHookV2.sol", "contracts/canonical_v2/SpiralStateV2.sol"]

# Etherscan settings of the verified contract (getsourcecode, standard-json input).
SETTINGS = {
    "optimizer": {"enabled": True, "runs": 1},
    "evmVersion": "cancun",
    "viaIR": True,
    "libraries": {
        "contracts/canonical_v2/SpiralLibV2.sol": {"SpiralLibV2": "0x" + LIB},
        MAIN: {"SpiralLibV2": "0x" + LIB},
    },
    "outputSelection": {
        "*": {"*": ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences", "storageLayout"], "": ["ast"]}
    },
}


def solc_path():
    if len(sys.argv) > 1:
        return sys.argv[1]
    if os.environ.get("SOLC"):
        return os.environ["SOLC"]
    return os.path.expanduser("~/Library/Application Support/svm/0.8.26/solc-0.8.26")


def load_sources():
    src_dir = os.path.join(ROOT, "sources", "SpiralHookV2_172557")
    meta = json.load(open(os.path.join(src_dir, "_meta.json")))
    assert meta["compiler"] == "v0.8.26+commit.8a97fa7a", meta
    keys = [l.strip() for l in open(os.path.join(HERE, "source-keys.txt")) if l.strip()]
    out = {}
    for k in keys:
        flat = k.lstrip("@").replace("/", "_")
        out[k] = open(os.path.join(src_dir, flat), encoding="utf-8", newline="").read()
    return out


def compile_hook(sources):
    inp = {"language": "Solidity", "sources": {k: {"content": v} for k, v in sources.items()}, "settings": SETTINGS}
    r = subprocess.run([solc_path(), "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True)
    out = json.loads(r.stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        raise SystemExit("\n".join(errs))
    contract = out["contracts"][MAIN]["SpiralHookV2"]
    c = contract["evm"]["deployedBytecode"]
    # type ids embed AST ids (t_struct(Band)1234_storage), which shift when lines are added
    layout = [(v["label"], v["slot"], v["offset"], re.sub(r"\)\d+", ")", v["type"])) for v in contract["storageLayout"]["storage"]]
    obj = c["object"]
    assert "__$" not in obj, "library placeholder left unlinked"
    names = {}

    def walk(n):
        if isinstance(n, dict):
            if n.get("nodeType") == "VariableDeclaration" and n.get("mutability") == "immutable":
                names[str(n["id"])] = n["name"]
            for v in n.values():
                walk(v)
        elif isinstance(n, list):
            for v in n:
                walk(v)

    for s in out["sources"].values():
        walk(s.get("ast"))
    refs = {names[i]: r for i, r in c["immutableReferences"].items()}
    return bytes.fromhex(obj), refs, layout


def strip_cbor(code):
    n = int.from_bytes(code[-2:], "big")
    return code[: len(code) - n - 2]


def main():
    state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
    onchain = bytes.fromhex(state["accounts"][HOOK]["code"][2:])
    sources = load_sources()

    orig, orig_refs, orig_layout = compile_hook(sources)
    assert len(orig) == len(onchain), (len(orig), len(onchain))
    a, b = bytearray(strip_cbor(orig)), bytearray(onchain[: len(strip_cbor(orig))])
    for refs in orig_refs.values():
        for r in refs:
            a[r["start"] : r["start"] + r["length"]] = bytes(r["length"])
            b[r["start"] : r["start"] + r["length"]] = bytes(r["length"])
    assert a == b, "the original verified source does not reproduce the deployed runtime"
    print(f"original source reproduces the deployed runtime ({len(onchain)} bytes, metadata hash aside)")

    for f in PATCHED:
        p = open(os.path.join(HERE, "src", f), encoding="utf-8", newline="").read()
        assert p != sources[f], f
        sources[f] = p
    patched, new_refs, new_layout = compile_hook(sources)
    assert new_layout[: len(orig_layout)] == orig_layout, "patched storage layout must extend the original"
    print(f"storage layout kept; appended: {[v[0] + ' @ slot ' + v[1] for v in new_layout[len(orig_layout):]]}")
    out = bytearray(patched)
    for name, refs in new_refs.items():
        r0 = orig_refs[name][0]
        value = onchain[r0["start"] : r0["start"] + r0["length"]]
        for r in refs:
            out[r["start"] : r["start"] + r["length"]] = value
    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    dst = os.path.join(HERE, "runtime", HOOK + ".hex")
    open(dst, "w").write("0x" + out.hex() + "\n")
    print(f"patched runtime: {len(out)} bytes, immutables carried: {', '.join(sorted(new_refs))} -> patch/runtime/{HOOK}.hex")


if __name__ == "__main__":
    main()
