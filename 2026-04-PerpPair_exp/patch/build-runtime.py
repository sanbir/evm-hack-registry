#!/usr/bin/env python3
"""Build the patched runtime of Denaria's PerpPair (Linea 0xB68396dD4230253d27589e2004Ac37389836AE17).

PerpPair is verified on Lineascan, but it was compiled with a custom Yul optimizer step
sequence (settings.optimizer.details.yulDetails.optimizerSteps). Without those exact
settings the verified source does not recompile to the deployed bytecode, so the site's
generic builder cannot reproduce it and the Playground bundle has no source view for it.
This script compiles with the full standard-json settings from the Lineascan verification:

  1. compiles the verified sources (sources/PerpPair_B68396/) and checks that the result
     is byte-identical to the deployed runtime in anvil_state.json (after carrying the
     constructor-set immutables over), so the settings are proven exact;
  2. compiles again with src/perpModules/internalPerpLogic.sol replaced by
     patch/src/src/perpModules/internalPerpLogic.sol (the fix), carries the same
     immutable values over, and writes patch/runtime/<address>.hex for the forge test.

Usage (from the registry folder):  python3 patch/build-runtime.py
Needs the native solc 0.8.30 (Foundry's svm cache, or set SOLC=/path/to/solc-0.8.30).
"""

import json
import os
import subprocess
import sys

ADDRESS = "0xb68396dd4230253d27589e2004ac37389836ae17"
CONTRACT = ("src/PerpPair.sol", "PerpPair")
PATCHED_FILE = "src/perpModules/internalPerpLogic.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
FOLDER = os.path.dirname(HERE)
SRC_DIR = os.path.join(FOLDER, "sources", "PerpPair_B68396")

# Standard-json source keys of the Lineascan verification; sources/ stores each one
# with "/" replaced by "_".
SOURCE_KEYS = [
    "src/PerpPair.sol",
    "src/perpModules/perpLiquidation.sol",
    "src/util/UtilMath.sol",
    "src/perpModules/perpAutoClose.sol",
    "src/CL_oracle_middleware/interfaces/IOracleMiddleware.sol",
    "lib/openzeppelin-contracts/contracts/utils/ReentrancyGuardTransient.sol",
    "lib/openzeppelin-contracts/contracts/utils/math/Math.sol",
    "lib/openzeppelin-contracts/contracts/utils/math/SignedMath.sol",
    "lib/openzeppelin-contracts/contracts/utils/math/SafeCast.sol",
    "src/util/CurveMath.sol",
    "src/interfaces/IPerpPair.sol",
    "src/storage/PerpStorage.sol",
    "src/perpModules/perpTrade.sol",
    "lib/openzeppelin-contracts/contracts/utils/TransientSlot.sol",
    "lib/openzeppelin-contracts/contracts/utils/Panic.sol",
    "lib/openzeppelin-contracts/contracts/access/AccessControl.sol",
    "src/perpModules/perpLiquidity.sol",
    "lib/openzeppelin-contracts/contracts/access/IAccessControl.sol",
    "lib/openzeppelin-contracts/contracts/utils/Context.sol",
    "lib/openzeppelin-contracts/contracts/utils/introspection/ERC165.sol",
    "src/perpModules/internalPerpLogic.sol",
    "src/util/MatrixMath.sol",
    "src/manager/FeeManager.sol",
    "lib/openzeppelin-contracts/contracts/utils/introspection/IERC165.sol",
    "src/perpModules/perpFunding.sol",
    "src/interfaces/IVault.sol",
    "src/perpModules/perpConfig.sol",
    "lib/openzeppelin-contracts/contracts/metatx/ERC2771Context.sol",
]

# settings of the Lineascan standard-json verification (v0.8.30+commit.73712a01)
SETTINGS = {
    "remappings": [
        "@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/",
        "@openzeppelin/contracts@4.9.0/=lib/openzeppelin-contracts@4.9.0/contracts/",
        "@chainlink/contracts/=lib/chainlink/contracts/",
        "@credible-std /= lib/credible-std/",
        "@openzeppelin/contracts-upgradeable/=lib/openzeppelin-contracts-upgradeable/contracts/",
        "chainlink/=lib/chainlink/",
        "credible-std/=lib/credible-std/src/",
        "ds-test/=lib/openzeppelin-contracts/lib/forge-std/lib/ds-test/src/",
        "erc4626-tests/=lib/openzeppelin-contracts/lib/erc4626-tests/",
        "forge-std/=lib/forge-std/src/",
        "halmos-cheatcodes/=lib/openzeppelin-contracts/lib/halmos-cheatcodes/src/",
        "openzeppelin-contracts-upgradeable/=lib/openzeppelin-contracts-upgradeable/",
        "openzeppelin-contracts/=lib/openzeppelin-contracts/",
        "openzeppelin-contracts@4.9.0/=lib/openzeppelin-contracts@4.9.0/",
        "openzeppelin-contracts@5.0.0/=lib/openzeppelin-contracts@5.0.0/",
        "openzeppelin-foundry-upgrades/=lib/openzeppelin-foundry-upgrades/src/",
        "openzeppelin/=lib/openzeppelin-contracts@4.9.0/contracts/",
    ],
    "optimizer": {
        "enabled": True,
        "runs": 1,
        "details": {
            "yul": True,
            "yulDetails": {
                "optimizerSteps": "dhfoDgvulfnTUtnIf[xa[r]EscLMcCTUtTOntnfDIulLculVcul[j]Tpeulxa[rul]xa[r]cLgvifCTUca[r]LSsTOtfDnca[r]Iulc]jmul[jul]VcTOculjmul"
            },
        },
    },
    "metadata": {"useLiteralContent": False, "bytecodeHash": "ipfs", "appendCBOR": True},
    "evmVersion": "prague",
    "viaIR": True,
    # solc links a library by the file that defines it
    "libraries": {
        "src/manager/FeeManager.sol": {"FeeManager": "0xf1b5180b7aeabd55a9c57e53e31685a6e6ef7ae8"},
        "src/util/CurveMath.sol": {"CurveMath": "0x78197fe93999e34d5a688e1819923c66dcf8f4db"},
        "src/util/MatrixMath.sol": {"MatrixMath": "0x95776062d4e200a6ea701ea8114ab32b871c8f00"},
        "src/util/UtilMath.sol": {"UtilMath": "0x0ef31752a4d7bef5a46b378873613f706255b9cd"},
    },
    "outputSelection": {
        "*": {"*": ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"], "": ["ast"]}
    },
}


def find_solc():
    if os.environ.get("SOLC"):
        return os.environ["SOLC"]
    home = os.path.expanduser("~")
    for p in (
        os.path.join(home, "Library", "Application Support", "svm", "0.8.30", "solc-0.8.30"),
        os.path.join(home, ".svm", "0.8.30", "solc-0.8.30"),
    ):
        if os.path.exists(p):
            return p
    sys.exit("solc 0.8.30 not found (run `forge build` once with solc 0.8.30, or set SOLC)")


def read(p):
    with open(p, "r", encoding="utf-8", newline="") as f:
        return f.read()


def compile_runtime(solc, sources):
    inp = {"language": "Solidity", "sources": {k: {"content": v} for k, v in sources.items()}, "settings": SETTINGS}
    r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True, check=True)
    out = json.loads(r.stdout)
    errors = [e for e in out.get("errors", []) if e["severity"] == "error"]
    if errors:
        sys.exit("\n".join(e["formattedMessage"] for e in errors))
    c = out["contracts"][CONTRACT[0]][CONTRACT[1]]["evm"]["deployedBytecode"]
    if "__$" in c["object"]:
        sys.exit("unlinked library placeholder in the runtime")
    names = {}  # immutable AST id -> declaration name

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
        walk(s["ast"])
    refs = {names[i]: v for i, v in c.get("immutableReferences", {}).items()}
    return bytearray.fromhex(c["object"]), refs


def main():
    solc = find_solc()
    with open(os.path.join(FOLDER, "anvil_state.json")) as f:
        accounts = json.load(f)["accounts"]
    onchain = bytes.fromhex(accounts[ADDRESS]["code"][2:])

    sources = {k: read(os.path.join(SRC_DIR, k.replace("/", "_"))) for k in SOURCE_KEYS}

    # 1. the verified sources + settings must reproduce the deployed runtime
    orig, orig_refs = compile_runtime(solc, sources)
    values = {}
    for name, refs in orig_refs.items():
        s, n = refs[0]["start"], refs[0]["length"]
        values[name] = onchain[s : s + n]
        for ref in refs:
            orig[ref["start"] : ref["start"] + ref["length"]] = values[name]
    # The dump pads the code with one trailing 0x00 byte (eth_getCode returns 24,427 bytes).
    deployed = onchain.rstrip(b"\x00") if len(onchain) > len(orig) else onchain
    # Compare the code regions; the CBOR metadata trailer (its length is in the last two
    # bytes) only hashes the compiler input and differs from the verification's.
    cbor = int.from_bytes(orig[-2:], "big") + 2
    if len(orig) != len(deployed) or bytes(orig[:-cbor]) != deployed[:-cbor]:
        sys.exit(f"original sources do not reproduce the deployed runtime ({len(orig)} vs {len(deployed)} bytes)")
    print(
        f"original: {len(orig)} bytes, code identical to the deployed runtime apart from the "
        f"{cbor}-byte metadata trailer (immutables carried: {', '.join(values) or 'none'})"
    )

    # 2. compile the patched copy with the same settings, carry the immutables over
    patched_src = read(os.path.join(HERE, "src", PATCHED_FILE))
    if patched_src == sources[PATCHED_FILE]:
        sys.exit("patched copy is identical to the original")
    sources[PATCHED_FILE] = patched_src
    patched, patched_refs = compile_runtime(solc, sources)
    for name, refs in patched_refs.items():
        if name not in values:
            sys.exit(f"patched contract adds immutable {name}")
        for ref in refs:
            patched[ref["start"] : ref["start"] + ref["length"]] = values[name]

    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{ADDRESS}.hex")
    with open(out, "w") as f:
        f.write("0x" + patched.hex() + "\n")
    print(f"patched:  {len(patched)} bytes -> {os.path.relpath(out, FOLDER)}")


if __name__ == "__main__":
    main()
