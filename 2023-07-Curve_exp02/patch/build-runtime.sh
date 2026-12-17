#!/bin/bash
# Build patch/runtime/0x8301ae4fc9c624d1d396cbdaa1ed877821d7c511.hex for the forge-only patch.
#
# The crv/ETH pool is Vyper 0.3.0, which crypto-training's build-poc-patch.mjs cannot compile
# (solc only), so the patched runtime is built here with the pool's own compiler:
#   1. compile the verified source (sources/Vyper_contract_8301AE/Vyper_contract.sol) and check
#      that it reproduces the pool's runtime in anvil_state.json. The on-chain code is the
#      compiler's runtime plus one trailing 0x00 byte (the 0.3.0 deployer returns one byte more
#      than the runtime; it is never executed);
#   2. compile patch/src/Vyper_contract.vy the same way and write it, with the same trailing
#      byte, to patch/runtime/<pool>.hex;
#   3. check that the patched storage layout keeps every original slot (vyper -f layout).
#
# Needs the official Vyper 0.3.0 binary or package:
#   VYPER=/path/to/vyper.0.3.0+commit.8a23feb.<os> patch/build-runtime.sh     (from the PoC folder)
# Each compile takes a few minutes.
set -euo pipefail
cd "$(dirname "$0")/.."
VYPER="${VYPER:-vyper}"
POOL=0x8301ae4fc9c624d1d396cbdaa1ed877821d7c511
ORIG=sources/Vyper_contract_8301AE/Vyper_contract.sol
PATCHED=patch/src/Vyper_contract.vy
OUT=patch/runtime/$POOL.hex
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ver="$("$VYPER" --version)"
case "$ver" in 0.3.0*) ;; *) echo "need Vyper 0.3.0, got $ver" >&2; exit 1 ;; esac

cp "$ORIG" "$TMP/orig.vy"
cp "$PATCHED" "$TMP/patched.vy"
"$VYPER" -f bytecode_runtime "$TMP/orig.vy" > "$TMP/orig.hex"
"$VYPER" -f bytecode_runtime "$TMP/patched.vy" > "$TMP/patched.hex"
"$VYPER" -f layout "$TMP/orig.vy" > "$TMP/orig.layout.json"
"$VYPER" -f layout "$TMP/patched.vy" > "$TMP/patched.layout.json"

python3 - "$POOL" "$TMP" "$OUT" <<'EOF'
import json, sys
pool, tmp, out = sys.argv[1:4]
st = json.load(open("anvil_state.json"))
accs = st.get("accounts", st)
def strip0x(h):
    h = h.strip().lower()
    return h[2:] if h.startswith("0x") else h
onchain = strip0x(next(v["code"] for k, v in accs.items() if k.lower() == pool))
def hexof(p):
    return strip0x(open(p).read())
orig, patched = hexof(f"{tmp}/orig.hex"), hexof(f"{tmp}/patched.hex")
if onchain != orig + "00":
    sys.exit("the verified source does not reproduce the on-chain runtime")
print(f"original source reproduces the on-chain runtime ({len(onchain)//2} bytes, incl. the trailing 0x00)")
a = json.load(open(f"{tmp}/orig.layout.json"))
b = json.load(open(f"{tmp}/patched.layout.json"))
for k, v in a.items():
    if b.get(k) != v:
        sys.exit(f"storage layout changed for {k}: {v} -> {b.get(k)}")
for k in sorted(set(b) - set(a)):
    print(f"new storage: {k} -> slot {b[k]['slot']}")
open(out, "w").write("0x" + patched + "00\n")
print(f"wrote {out} ({len(patched)//2 + 1} bytes)")
EOF
