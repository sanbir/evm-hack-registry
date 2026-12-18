#!/usr/bin/env python3
"""Build patch/runtime/<bce>.hex for this forge-only patch.

The vulnerable contract is the BCE token below. It is verified on BscScan and Sourcify
(sources/BCE_cdb189/, 16 files, solc v0.8.33+commit.64118f21, optimizer 200 runs,
evmVersion prague, no viaIR), but the Playground bundle has no contractSources entry for
it, so build-poc-patch.mjs cannot build an overlay.

This script compiles the verified sources with those settings (file paths and remappings
as in the Sourcify match) and checks that they reproduce BCE's runtime in anvil_state.json:
every byte before the trailing CBOR metadata, with the one immutable (uniswapV2Pair) and
the address of the external library Helper taken from the deployed code. It then compiles
the same set with patch/src/src/BCE.sol in place of src/BCE.sol, copies the deployed
immutable value and Helper address into the patched runtime and writes
patch/runtime/<bce>.hex, which the Foundry test etches over the token.

Usage (from the PoC folder): python3 patch/build-runtime.py [path-to-solc-0.8.33]
"""
import json, os, subprocess, sys

BCE = "0xcdb189d377ac1cf9d7b1d1a988f2025b99999999"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SOURCES = os.path.join(ROOT, "sources", "BCE_cdb189")  # verified files, "/" written as "_"
PATCHED = os.path.join(HERE, "src", "src", "BCE.sol")
OUT = os.path.join(HERE, "runtime", BCE + ".hex")
SOLC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/Library/Application Support/svm/0.8.33/solc-0.8.33")

PATHS = [
    "src/BCE.sol",
    "src/Const.sol",
    "src/interface/IR.sol",
    "src/interface/IDividendTracker.sol",
    "src/lib/Helper.sol",
    "src/lib/SafeMath.sol",
    "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol",
    "lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol",
    "lib/openzeppelin-contracts/contracts/token/ERC20/extensions/IERC20Metadata.sol",
    "lib/openzeppelin-contracts/contracts/access/Ownable.sol",
    "lib/openzeppelin-contracts/contracts/utils/Context.sol",
    "lib/openzeppelin-contracts/contracts/interfaces/draft-IERC6093.sol",
    "lib/uniswap/v2-core/contracts/interfaces/IUniswapV2Pair.sol",
    "lib/uniswap/v2-core/contracts/interfaces/IUniswapV2Factory.sol",
    "lib/uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router01.sol",
    "lib/uniswap/v2-periphery/contracts/interfaces/IUniswapV2Router02.sol",
]
SETTINGS = {
    "optimizer": {"enabled": True, "runs": 200},
    "evmVersion": "prague",
    "viaIR": False,
    "remappings": ["@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/", "@uniswap/=lib/uniswap/"],
    "outputSelection": {"src/BCE.sol": {"BCE": [
        "evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences",
        "evm.deployedBytecode.linkReferences"]}},
}


def read(path):
    with open(path, newline="") as f:
        return f.read()


def compile_bce(bce_path):
    sources = {p: {"content": read(os.path.join(SOURCES, p.replace("/", "_")))} for p in PATHS}
    sources["src/BCE.sol"] = {"content": read(bce_path)}
    inp = {"language": "Solidity", "sources": sources, "settings": SETTINGS}
    out = json.loads(subprocess.run([SOLC, "--standard-json"], input=json.dumps(inp),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    d = out["contracts"]["src/BCE.sol"]["BCE"]["evm"]["deployedBytecode"]
    return d["object"], d.get("immutableReferences") or {}, d.get("linkReferences") or {}


def link(code, links, deployed):
    """Fill the external-library placeholders (Helper) with the addresses the deployed code calls."""
    code = list(code)
    for file, libs in links.items():
        for name, places in libs.items():
            addrs = {deployed[2 * p["start"]: 2 * (p["start"] + p["length"])] for p in places}
            if len(addrs) != 1:
                sys.exit(f"library {file}:{name}: inconsistent addresses in the deployed code")
            addr = addrs.pop()
            print(f"library {file}:{name} linked at 0x{addr}")
            for p in places:
                code[2 * p["start"]: 2 * (p["start"] + p["length"])] = list(addr)
    return "".join(code)


def immutable_values(code, refs):
    """{ast id: value hex} read from `code` at the compiler's immutable offsets."""
    vals = {}
    for ident, places in refs.items():
        seen = {code[2 * p["start"]: 2 * (p["start"] + p["length"])] for p in places}
        if len(seen) != 1:
            sys.exit(f"immutable {ident}: inconsistent values in the deployed code")
        vals[ident] = seen.pop()
    return vals


def fill(code, refs, vals):
    code = list(code)
    for ident, places in refs.items():
        for p in places:
            code[2 * p["start"]: 2 * (p["start"] + p["length"])] = list(vals[ident])
    return "".join(code)


def code_only(h):  # drop the trailing CBOR metadata (ipfs hash + solc version)
    return h[: h.rfind("a2646970667358221220")]


state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
accounts = {k.lower(): v for k, v in state["accounts"].items()}
deployed = accounts[BCE]["code"].lower().removeprefix("0x")

original, orig_refs, orig_links = compile_bce(os.path.join(SOURCES, "src_BCE.sol"))
original = link(original, orig_links, deployed)
if len(orig_refs) != 1:
    sys.exit(f"expected one immutable (uniswapV2Pair), found {len(orig_refs)}")
vals = immutable_values(deployed, orig_refs)
if code_only(fill(original, orig_refs, vals)) != code_only(deployed):
    sys.exit("verified BCE does not reproduce the deployed runtime of " + BCE)
print(f"verified BCE reproduces {BCE} ({len(code_only(original)) // 2} bytes before metadata), "
      f"uniswapV2Pair = 0x{next(iter(vals.values()))[-40:]}")

patched, pat_refs, pat_links = compile_bce(PATCHED)
# The patch does not touch Helper: link the patched placeholders to the same library
# address (read from the deployed code at the ORIGINAL offsets).
lib_addr = {(f, n): deployed[2 * ps[0]["start"]: 2 * (ps[0]["start"] + ps[0]["length"])]
            for f, libs in orig_links.items() for n, ps in libs.items()}
for f, libs in pat_links.items():
    for n, ps in libs.items():
        for p in ps:
            patched = patched[: 2 * p["start"]] + lib_addr[(f, n)] + patched[2 * (p["start"] + p["length"]):]
if len(pat_refs) != 1:
    sys.exit("patched BCE changed the immutables")
# Same single immutable (uniswapV2Pair); its AST id may differ, its value does not.
patched = fill(patched, pat_refs, {next(iter(pat_refs)): next(iter(vals.values()))})
os.makedirs(os.path.dirname(OUT), exist_ok=True)
with open(OUT, "w") as f:
    f.write("0x" + patched + "\n")
print(f"wrote {os.path.relpath(OUT, ROOT)} ({len(patched) // 2} bytes, was {len(deployed) // 2})")
