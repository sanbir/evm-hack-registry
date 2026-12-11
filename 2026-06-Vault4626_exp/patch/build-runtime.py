#!/usr/bin/env python3
"""Build the patched Vault4626 implementation runtime for test/Vault4626_patch.sol.

The vault proxy 0x72dbAA8A... delegatecalls the implementation
0xD08579102fc28355C5839019b730Ce58F84E6a4d. That implementation is verified on
Basescan but has no source view in the Playground bundle, so this patch is
forge-only and the runtime is built here instead of by build-poc-patch.mjs.

Steps:
  1. fetch the implementation's verified standard-JSON input from Basescan
     (Etherscan V2, chain 8453; needs ETHERSCAN_API_KEY, read-only getsourcecode call),
  2. compile it unchanged with solc 0.8.22 (via-IR, optimizer 1 run, shanghai), link
     VaultMathLib to its deployed address 0x36734b8e... and write the UUPS `__self`
     immutable (the implementation's own address), then check the result equals the
     deployed runtime in anvil_state.json byte for byte,
  3. swap in patch/src/src/Vault4626.sol, compile, link and fill the immutable the same way,
  4. write patch/runtime/<address>.hex and patch/fix.diff.

The explorer's settings key the library under "src/Vault4626.sol" (the file that uses it),
so solc leaves link placeholders; they are filled here with the address from those settings.

Usage (from the PoC folder; compiling takes a few minutes per run because of via-IR):
  ETHERSCAN_API_KEY=... python3 patch/build-runtime.py
  SOLC=/path/to/solc-0.8.22 overrides the default svm location.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

ADDR = "0xd08579102fc28355c5839019b730ce58f84e6a4d"
FILE = "src/Vault4626.sol"
NAME = "Vault4626"
HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)

solc = os.environ.get("SOLC") or next(
    (p for p in (
        os.path.expanduser("~/Library/Application Support/svm/0.8.22/solc-0.8.22"),
        os.path.expanduser("~/.svm/0.8.22/solc-0.8.22"),
    ) if os.path.exists(p)),
    None,
)
if not solc:
    sys.exit("solc 0.8.22 not found; set SOLC=/path/to/solc-0.8.22")
key = os.environ.get("ETHERSCAN_API_KEY")
if not key:
    sys.exit("set ETHERSCAN_API_KEY (Etherscan V2, read-only getsourcecode)")

url = ("https://api.etherscan.io/v2/api?chainid=8453&module=contract&action=getsourcecode"
       f"&address={ADDR}&apikey={key}")
res = json.load(urllib.request.urlopen(url))["result"][0]
src = res["SourceCode"]
inp = json.loads(src[1:-1] if src.startswith("{{") else src)
inp["settings"]["outputSelection"] = {FILE: {NAME: ["evm.deployedBytecode.object",
                                                   "evm.deployedBytecode.immutableReferences"]}}
lib_addrs = [a for libs in inp["settings"].get("libraries", {}).values() for a in libs.values()]
assert len(lib_addrs) == 1, "expected exactly one linked library (VaultMathLib)"
LIB = lib_addrs[0].lower()[2:]


def compile_runtime(content):
    i = json.loads(json.dumps(inp))
    i["sources"][FILE]["content"] = content
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(i),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    bc = out["contracts"][FILE][NAME]["evm"]["deployedBytecode"]
    code = re.sub(r"__\$[0-9a-f]{34}\$__", LIB, bc["object"])
    # UUPSUpgradeable.__self = address(this) of the implementation
    for refs in (bc.get("immutableReferences") or {}).values():
        for r in refs:
            s, n = 2 * r["start"], 2 * r["length"]
            code = code[:s] + ADDR[2:].rjust(n, "0") + code[s + n:]
    return code


state = json.load(open(os.path.join(POC, "anvil_state.json")))
accounts = state.get("accounts", state)
onchain = next(v["code"] for k, v in accounts.items() if k.lower() == ADDR)[2:].lower()
original = inp["sources"][FILE]["content"]
rebuilt = compile_runtime(original)
if rebuilt != onchain:
    sys.exit("the verified source does not recompile to the deployed runtime")
print(f"original source reproduces the deployed runtime ({len(rebuilt) // 2} bytes)")

patched_path = os.path.join(HERE, "src", FILE)
patched = open(patched_path, newline="").read()
runtime = compile_runtime(patched)
os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
with open(os.path.join(HERE, "runtime", f"{ADDR}.hex"), "w") as f:
    f.write("0x" + runtime + "\n")
print(f"wrote patch/runtime/{ADDR}.hex ({len(runtime) // 2} bytes)")

with tempfile.NamedTemporaryFile("w", suffix=".sol", delete=False, newline="") as t:
    t.write(original)
d = subprocess.run(["diff", "-U3", "--label", f"a/{FILE}", "--label", f"b/{FILE}", t.name, patched_path],
                   capture_output=True, text=True)
os.unlink(t.name)
with open(os.path.join(HERE, "fix.diff"), "w") as f:
    f.write(d.stdout)
print("wrote patch/fix.diff")
