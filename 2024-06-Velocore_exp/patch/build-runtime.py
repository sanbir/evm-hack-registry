#!/usr/bin/env python3
"""Build the patched runtime of the Velocore USDC.e/ETH ConstantProductPool.

The pool 0xe2c67a9b15e9e7ff8a9cb0dfb8fee5609923e5db is not verified on Lineascan, but it
was created by the verified ConstantProductPoolFactory 0xbe6c6a389b82306e88d74d1692b67285a9db9a47,
whose verified standard-JSON input contains src/pools/constant-product/ConstantProductPool.sol.

This script:
  1. downloads the factory's verified standard-JSON input (Etherscan V2, chain 59144);
  2. compiles ConstantProductPool with the factory's exact settings (solc 0.8.19, via-IR,
     optimizer 1000 runs, paris) and checks that the result equals the pool's on-chain runtime
     (from anvil_state.json) byte for byte, ignoring only immutable slots and the CBOR metadata;
  3. swaps in patch/src/src/pools/constant-product/ConstantProductPool.sol, compiles again,
     fills every immutable slot with the value the deployed pool holds, keeps the deployed
     pool's metadata tail, and writes patch/runtime/<pool>.hex.

Usage (from the PoC folder):
  ETHERSCAN_API_KEY=... python3 patch/build-runtime.py /path/to/solc-0.8.19
"""
import json, os, subprocess, sys, urllib.request

POOL = "0xe2c67a9b15e9e7ff8a9cb0dfb8fee5609923e5db"
FACTORY = "0xbe6c6a389b82306e88d74d1692b67285a9db9a47"
FILE = "src/pools/constant-product/ConstantProductPool.sol"
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def fetch_std_json():
    key = os.environ.get("ETHERSCAN_API_KEY")
    if not key:
        sys.exit("set ETHERSCAN_API_KEY")
    url = (f"https://api.etherscan.io/v2/api?chainid=59144&module=contract&action=getsourcecode"
           f"&address={FACTORY}&apikey={key}")
    r = json.load(urllib.request.urlopen(url))["result"][0]
    assert r["CompilerVersion"].startswith("v0.8.19"), r["CompilerVersion"]
    s = r["SourceCode"]
    if s.startswith("{{"):
        s = s[1:-1]
    return json.loads(s)


def compile_pool(solc, std):
    std = json.loads(json.dumps(std))
    std["settings"]["outputSelection"] = {
        FILE: {"ConstantProductPool": ["evm.deployedBytecode.object", "evm.deployedBytecode.immutableReferences"]}
    }
    out = json.loads(subprocess.run([solc, "--standard-json"], input=json.dumps(std), capture_output=True,
                                    text=True, check=True).stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    d = out["contracts"][FILE]["ConstantProductPool"]["evm"]["deployedBytecode"]
    refs = [d["immutableReferences"][k] for k in sorted(d["immutableReferences"], key=int)]
    return bytearray(bytes.fromhex(d["object"])), refs


def body_len(code):
    return len(code) - int.from_bytes(code[-2:], "big") - 2


def main():
    solc = sys.argv[1]
    state = json.load(open(os.path.join(ROOT, "anvil_state.json")))
    onchain = bytes.fromhex(state["accounts"][POOL]["code"][2:])
    std = fetch_std_json()

    # 1. the verified source reproduces the deployed runtime
    orig, orefs = compile_pool(solc, std)
    values = []
    a, b = bytearray(orig), bytearray(onchain)
    for refs in orefs:
        vals = {onchain[r["start"]:r["start"] + 32] for r in refs}
        assert len(vals) == 1, "immutable with several values"
        values.append(vals.pop())
        for r in refs:
            a[r["start"]:r["start"] + 32] = b"\0" * 32
            b[r["start"]:r["start"] + 32] = b"\0" * 32
    n = body_len(orig)
    assert a[:n] == b[:n], "verified source does not reproduce the on-chain runtime"
    tail = onchain[n:]  # the deployed CBOR metadata (and its trailing byte), kept as is
    print(f"verified source == on-chain runtime ({n} code bytes, {len(orefs)} immutables)")

    # 2. compile the patched source and fill the deployed immutables
    std["sources"][FILE]["content"] = open(os.path.join(HERE, "src", FILE), newline="").read()
    pat, prefs = compile_pool(solc, std)
    assert [len(r) for r in prefs] == [len(r) for r in orefs], "immutable layout changed"
    for refs, v in zip(prefs, values):
        for r in refs:
            pat[r["start"]:r["start"] + 32] = v
    runtime = bytes(pat[:body_len(pat)]) + tail
    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    out = os.path.join(HERE, "runtime", f"{POOL}.hex")
    open(out, "w").write("0x" + runtime.hex() + "\n")
    print(f"wrote {os.path.relpath(out, ROOT)} ({len(runtime)} bytes)")


main()
