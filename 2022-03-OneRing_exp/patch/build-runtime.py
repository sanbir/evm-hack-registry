#!/usr/bin/env python3
"""Build the patched strategy runtimes for the OneRing forge-only patch.

The three OneRing sub-strategy implementations are verified on FTMScan, but FTMScan is
offline and Etherscan V2 does not serve Fantom, so the Playground bundle has no source for
them and build-poc-patch.mjs cannot be used. patch/src/*.sol are the verified sources as
mirrored (flattened, one block per original file) by
https://github.com/tintinweb/smart-contract-sanctuary-fantom (contracts/mainnet/<xx>/<Address>_<Name>.sol),
with the fix applied.

For each target this script
  1. reconstructs the ORIGINAL source by reverse-applying patch/fix.diff, compiles it with
     solc 0.6.12 (optimizer on, 200 runs) and checks that it reproduces the runtime stored in
     anvil_state.json at the implementation address (metadata hash excluded);
  2. compiles the PATCHED source with the same settings and writes
     patch/runtime/<address>.hex, which test/OneRing_patch.sol etches over the implementation.

Usage (from the PoC folder):  python3 patch/build-runtime.py
Needs solc 0.6.12: $SOLC, or `svm install 0.6.12` / foundry's svm cache.
"""
import glob, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
POC = os.path.dirname(HERE)

TARGETS = [
    ("0xc5400b93c1e79fc36a08b94d3ddc8071b7899785", "SpookyFantomMaiUsdcStrategy"),
    ("0x35897aee0cb4c09178826004db2b18af79e49c4c", "SpiritFantomFraxUsdcStrategy"),
    ("0x511843eaff1550207950c728f3e8c989f5f50a2a", "SpiritFantomMimUsdcStrategy"),
]


def find_solc():
    if os.environ.get("SOLC"):
        return os.environ["SOLC"]
    for pat in ["~/Library/Application Support/svm/0.6.12/solc-0.6.12", "~/.svm/0.6.12/solc-0.6.12",
                "~/.foundry/solc/*0.6.12*", "~/.foundry/solc/**/solc-0.6.12*"]:
        hits = glob.glob(os.path.expanduser(pat), recursive=True)
        if hits:
            return hits[0]
    sys.exit("solc 0.6.12 not found: set SOLC=/path/to/solc-0.6.12")


def split_files(src):
    """The mirror concatenates the original files; each starts at its pragma (after SPDX)."""
    lines = src.split("\n")
    starts = []
    for i, l in enumerate(lines):
        if l.startswith("pragma solidity"):
            j = i
            while j > 0 and (lines[j - 1].startswith("// SPDX") or lines[j - 1].strip() == ""):
                j -= 1
            starts.append(j)
    starts[0] = 0
    starts.append(len(lines))
    return ["\n".join(lines[starts[k]:starts[k + 1]]) for k in range(len(starts) - 1)]


def compile_runtime(solc, src, name):
    """Rebuild the multi-file project: one source unit per original file, imports rewired."""
    parts = split_files(src)
    defs = {}
    for i, p in enumerate(parts):
        for m in re.finditer(r"^(?:abstract\s+)?(?:contract|library|interface)\s+(\w+)", p, re.M):
            defs[m.group(1)] = i
    sources = {}
    for i, p in enumerate(parts):
        want = [re.search(r"(\w+)\.sol", m).group(1) for m in re.findall(r'^\s*import\s+"([^"]+)"', p, re.M)]
        imps = "".join('import "./f%d.sol"; ' % defs[w] for w in want if defs.get(w, i) != i)
        body = "\n".join("" if (re.match(r"\s*import\s", l) or "SPDX-License" in l) else l for l in p.split("\n"))
        body = re.sub(r"(pragma solidity[^;]*;)", lambda m: m.group(1) + " " + imps, body, count=1)
        sources["f%d.sol" % i] = {"content": body}
    inp = {
        "language": "Solidity",
        "sources": sources,
        "settings": {"optimizer": {"enabled": True, "runs": 200},
                     "outputSelection": {"*": {"*": ["evm.deployedBytecode.object"]}}},
    }
    r = subprocess.run([solc, "--standard-json"], input=json.dumps(inp), capture_output=True, text=True)
    out = json.loads(r.stdout)
    errs = [e["formattedMessage"] for e in out.get("errors", []) if e["severity"] == "error"]
    if errs:
        sys.exit("\n".join(errs))
    for cs in out["contracts"].values():
        if name in cs:
            return cs[name]["evm"]["deployedBytecode"]["object"]
    sys.exit("contract %s not found in compiler output" % name)


def strip_metadata(h):
    i = h.rfind("a264697066735822")  # CBOR {"ipfs": ...} appended by solc
    return h[:i] if i > 0 else h


def originals():
    """Reverse-apply fix.diff to copies of the patched files."""
    tmp = tempfile.mkdtemp()
    shutil.copytree(os.path.join(HERE, "src"), os.path.join(tmp, "src"))
    with open(os.path.join(HERE, "fix.diff"), "rb") as d:
        r = subprocess.run(["patch", "-R", "-p1", "-s", "-d", os.path.join(tmp, "src")], stdin=d, capture_output=True)
    if r.returncode:
        sys.exit("reverse-applying fix.diff failed: " + (r.stdout + r.stderr).decode())
    return tmp


def main():
    solc = find_solc()
    state = json.load(open(os.path.join(POC, "anvil_state.json")))["accounts"]
    orig_dir = originals()
    os.makedirs(os.path.join(HERE, "runtime"), exist_ok=True)
    ok = True
    for addr, name in TARGETS:
        onchain = state[addr]["code"][2:]
        orig = compile_runtime(solc, open(os.path.join(orig_dir, "src", name + ".sol")).read(), name)
        match = strip_metadata(orig) == strip_metadata(onchain)
        ok &= match
        patched = compile_runtime(solc, open(os.path.join(HERE, "src", name + ".sol")).read(), name)
        with open(os.path.join(HERE, "runtime", addr + ".hex"), "w") as f:
            f.write("0x" + patched + "\n")
        print("%s %-30s original %s on-chain runtime; patched runtime %d bytes -> patch/runtime/%s.hex"
              % (addr, name, "MATCHES" if match else "DOES NOT MATCH", len(patched) // 2, addr))
    shutil.rmtree(orig_dir)
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
