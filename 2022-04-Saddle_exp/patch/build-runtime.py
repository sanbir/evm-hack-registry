#!/usr/bin/env python3
"""Build the patched MetaSwapUtils runtime for test/Saddle_patch.sol.

The Saddle sUSD V2 metapool (0x824dcD...) delegatecalls the external library
MetaSwapUtils at 0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17 for swap(). That
library is verified on Etherscan but has no source view in the Playground bundle,
so this patch is forge-only and the runtime is built here instead of by
build-poc-patch.mjs.

Steps:
  1. fetch the library's verified standard-JSON input from Etherscan
     (needs ETHERSCAN_API_KEY; read-only getsourcecode call),
  2. compile it unchanged with solc 0.6.12 (optimizer 10000 runs, istanbul) and
     check the result equals the deployed runtime in anvil_state.json,
  3. swap in patch/src/contracts/meta/MetaSwapUtils.sol, compile again, and put the
     library's own address into the call-protection PUSH20 (the deployed library has
     it there; the compiler output has zeros),
  4. write patch/runtime/<address>.hex and patch/fix.diff.

Usage (from the PoC folder):
  ETHERSCAN_API_KEY=... python3 patch/build-runtime.py
  SOLC=/path/to/solc-0.6.12 overrides the default svm location.
"""
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

ADDR = "0x88cc4aa0dd6cf126b00c012dda9f6f4fd9388b17"
FILE = "contracts/meta/MetaSwapUtils.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)

solc = os.environ.get("SOLC") or next(
    (p for p in (
        os.path.expanduser("~/Library/Application Support/svm/0.6.12/solc-0.6.12"),
        os.path.expanduser("~/.svm/0.6.12/solc-0.6.12"),
    ) if os.path.exists(p)),
    None,
)
if not solc:
    sys.exit("solc 0.6.12 not found; set SOLC=/path/to/solc-0.6.12")
key = os.environ.get("ETHERSCAN_API_KEY")
if not key:
    sys.exit("set ETHERSCAN_API_KEY (Etherscan V2, read-only getsourcecode)")

url = ("https://api.etherscan.io/v2/api?chainid=1&module=contract&action=getsourcecode"
       f"&address={ADDR}&apikey={key}")
res = json.load(urllib.request.urlopen(url))["result"][0]
src = res["SourceCode"]
inp = json.loads(src[1:-1] if src.startswith("{{") else src)
inp["settings"]["outputSelection"] = {FILE: {"MetaSwapUtils": ["evm.deployedBytecode.object"]}}


def compile_runtime(content):
    i = json.loads(json.dumps(inp))
    i["sources"][FILE]["content"] = content
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(i),
                                    capture_output=True, text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    code = out["contracts"][FILE]["MetaSwapUtils"]["evm"]["deployedBytecode"]["object"]
    # library call protection: PUSH20 <own address> at offset 0
    assert code.startswith("73" + "00" * 20), "unexpected library prologue"
    return "73" + ADDR[2:] + code[42:]


state = json.load(open(os.path.join(POC, "anvil_state.json")))["accounts"]
onchain = next(v["code"] for k, v in state.items() if k.lower() == ADDR)[2:].lower()
original = inp["sources"][FILE]["content"]
rebuilt = compile_runtime(original)
if not onchain.startswith(rebuilt) or onchain[len(rebuilt):].strip("0"):
    sys.exit("the verified source does not recompile to the deployed runtime")
print("original source reproduces the deployed runtime")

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
