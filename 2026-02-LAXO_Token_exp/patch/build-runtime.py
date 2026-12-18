#!/usr/bin/env python3
"""Build patch/runtime/<laxo>.hex for this forge-only patch.

The vulnerable contract is LAXOToken (BSC 0x62951CaD7659393BF07fbe790cF898A3B6d317CB). It is
verified on BscScan (sources/LAXOToken_62951C/, 14 files, solc v0.8.20+commit.a1b79de6,
optimizer 200 runs, EVM shanghai), but the Playground bundle has no contractSources entry for
it, so build-poc-patch.mjs cannot build an overlay.

This script:
  1. compiles the verified source (the files in sources/LAXOToken_62951C/ under their
     Etherscan paths) and checks that it reproduces LAXO's runtime in anvil_state.json: every
     byte before the trailing CBOR metadata, with the 4 immutables (uniswapV2Pair, distributor,
     decimals, totalSupply) masked; the dump carries 2 zero bytes after the CBOR block, which are
     ignored;
  2. compiles patch/src/contracts/LAXOToken.sol with the same settings, checks that the storage
     layout and the set of immutables are unchanged, copies the on-chain immutable values into
     the patched runtime and writes patch/runtime/<laxo>.hex, which the Foundry test etches.

Usage (from the PoC folder): python3 patch/build-runtime.py
solc 0.8.20 comes from forge's svm cache.
"""
import json, os, subprocess, sys

LAXO = "0x62951cad7659393bf07fbe790cf898a3b6d317cb"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC = os.path.join(ROOT, "sources", "LAXOToken_62951C")
TARGET_FILE, TARGET = "contracts/LAXOToken.sol", "LAXOToken"
SETTINGS = {"optimizer": {"enabled": True, "runs": 200}, "evmVersion": "shanghai"}
FILES = {  # Etherscan path -> file in sources/LAXOToken_62951C/
    "contracts/LAXOToken.sol": "contracts_LAXOToken.sol",
    "contracts/Const.sol": "contracts_Const.sol",
    "contracts/abstract/ExcludedFromFeeList.sol": "contracts_abstract_ExcludedFromFeeList.sol",
    "contracts/abstract/dex/BaseUSDT.sol": "contracts_abstract_dex_BaseUSDT.sol",
    "contracts/abstract/dex/BaseUSDTWA.sol": "contracts_abstract_dex_BaseUSDTWA.sol",
    "contracts/abstract/token/ERC20.sol": "contracts_abstract_token_ERC20.sol",
    "contracts/interface/IProject.sol": "contracts_interface_IProject.sol",
    "contracts/lib/Helper.sol": "contracts_lib_Helper.sol",
    "@openzeppelin/contracts/token/ERC20/IERC20.sol": "openzeppelin_contracts_token_ERC20_IERC20.sol",
    "solmate/src/auth/Owned.sol": "solmate_src_auth_Owned.sol",
    "@uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol": "uniswap_v2-core_contracts_interfaces_IUniswapV2Factory.sol",
    "@uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol": "uniswap_v2-core_contracts_interfaces_IUniswapV2Pair.sol",
    "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router01.sol": "uniswap_v2-periphery_contracts_interfaces_IUniswapV2Router01.sol",
    "@uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol": "uniswap_v2-periphery_contracts_interfaces_IUniswapV2Router02.sol",
}
PATCHED = {TARGET_FILE: os.path.join(HERE, "src", TARGET_FILE)}
OUT = os.path.join(HERE, "runtime", LAXO + ".hex")


def find_solc():
    for d in ("~/Library/Application Support/svm/0.8.20", "~/.svm/0.8.20"):
        p = os.path.join(os.path.expanduser(d), "solc-0.8.20")
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.20 not found (run any forge build that uses 0.8.20)")


def read(path):
    with open(path, newline="") as fh:
        return fh.read()


def compile_(solc, overrides):
    sources = {k: {"content": read(overrides.get(k, os.path.join(SRC, v)))} for k, v in FILES.items()}
    sel = ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences", "storageLayout", "ast"]
    inp = {"language": "Solidity", "sources": sources,
           "settings": dict(SETTINGS, outputSelection={"*": {"*": [], "": ["ast"]}, TARGET_FILE: {TARGET: sel}})}
    o = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(inp),
                                  capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in o.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    c = o["contracts"][TARGET_FILE][TARGET]
    names = {}  # immutable AST id -> name
    def walk(n):
        if isinstance(n, dict):
            if n.get("nodeType") == "VariableDeclaration" and n.get("mutability") == "immutable":
                names[str(n["id"])] = n["name"]
            for v in n.values():
                walk(v)
        elif isinstance(n, list):
            for v in n:
                walk(v)
    for s in o["sources"].values():
        walk(s["ast"])
    d = c["evm"]["deployedBytecode"]
    imm = {names[i]: refs for i, refs in d["immutableReferences"].items()}
    layout = [(s["label"], s["slot"], s["offset"], s["type"]) for s in c["storageLayout"]["storage"]]
    return d["object"].lower(), imm, layout


def strip_cbor(h):
    return h[: -(int(h[-4:], 16) * 2 + 4)]


def main():
    solc = find_solc()
    with open(os.path.join(ROOT, "anvil_state.json")) as fh:
        accounts = {k.lower(): v for k, v in json.load(fh)["accounts"].items()}
    onchain = bytes.fromhex(accounts[LAXO]["code"].lower().removeprefix("0x"))

    orig, orig_imm, orig_layout = compile_(solc, {})
    body = bytearray(bytes.fromhex(strip_cbor(orig)))
    masked = bytearray(onchain[: len(body)])
    for refs in orig_imm.values():
        for r in refs:
            masked[r["start"]: r["start"] + r["length"]] = bytes(r["length"])
    if masked != body or onchain[len(orig) // 2:].strip(b"\0"):
        sys.exit("verified LAXOToken does not reproduce the deployed runtime of " + LAXO)
    print(f"verified LAXOToken reproduces {LAXO} ({len(body)} bytes before metadata, immutables: {', '.join(sorted(orig_imm))})")

    patched, imm, layout = compile_(solc, PATCHED)
    if layout != orig_layout:
        sys.exit(f"storage layout changed:\n{orig_layout}\n{layout}")
    if sorted(imm) != sorted(orig_imm):
        sys.exit(f"immutables changed: {sorted(orig_imm)} -> {sorted(imm)}")
    out = bytearray(bytes.fromhex(patched))
    for name, refs in imm.items():
        r0 = orig_imm[name][0]
        value = onchain[r0["start"]: r0["start"] + r0["length"]]
        for r in refs:
            out[r["start"]: r["start"] + r["length"]] = value
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w") as f:
        f.write("0x" + out.hex() + "\n")
    print(f"storage layout unchanged ({len(layout)} slots); immutables carried over")
    print(f"wrote {os.path.relpath(OUT, ROOT)} ({len(out)} bytes)")


if __name__ == "__main__":
    main()
