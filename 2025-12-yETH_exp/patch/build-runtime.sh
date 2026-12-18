#!/bin/bash
# Build patch/runtime/0xccd04073f4bdc4510927ea9ba350875c3c65bf81.hex for the forge-only patch.
#
# The yETH weighted stableswap pool is Vyper 0.3.10 (optimize gas, evm cancun), which
# crypto-training's build-poc-patch.mjs cannot compile (solc only), so the patched runtime is
# built here with the pool's own compiler:
#   1. compile the verified source and check that its runtime is a prefix of the pool's code in
#      anvil_state.json. What follows the runtime on chain is Vyper's immutable data section
#      (it holds the `token` immutable, the yETH token address); it is kept as is;
#   2. compile patch/src/<pool>.vy the same way and write it, followed by the same immutable
#      data, to patch/runtime/<pool>.hex;
#   3. check that the storage layout keeps every original slot (vyper -f layout) and that the
#      external ABI is unchanged.
#
# Needs the official Vyper 0.3.10 binary or package
# (https://github.com/vyperlang/vyper/releases/tag/v0.3.10, or `pip install vyper==0.3.10`):
#   VYPER=/path/to/vyper.0.3.10+commit.91361694.<os> patch/build-runtime.sh     (from the PoC folder)
set -euo pipefail
cd "$(dirname "$0")/.."
VYPER="${VYPER:-vyper}"
POOL=0xccd04073f4bdc4510927ea9ba350875c3c65bf81
ORIG="sources/yETH weighted stableswap pool_Ccd040/yETH weighted stableswap pool.sol"
PATCHED="patch/src/yETH weighted stableswap pool.vy"
OUT=patch/runtime/$POOL.hex
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ver="$("$VYPER" --version)"
case "$ver" in 0.3.10*) ;; *) echo "need Vyper 0.3.10, got $ver" >&2; exit 1 ;; esac

cp "$ORIG" "$TMP/orig.vy"
cp "$PATCHED" "$TMP/patched.vy"
for f in orig patched; do
  "$VYPER" -f bytecode_runtime "$TMP/$f.vy" > "$TMP/$f.hex"
  "$VYPER" -f layout "$TMP/$f.vy" > "$TMP/$f.layout.json"
  "$VYPER" -f abi "$TMP/$f.vy" > "$TMP/$f.abi.json"
done

mkdir -p patch/runtime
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
if not onchain.startswith(orig):
    sys.exit("the verified source does not reproduce the on-chain runtime")
tail = onchain[len(orig):]
if "1bed97cbc3c24a4fb5c069c6e311a967386131f7" not in tail:
    sys.exit(f"unexpected data after the runtime: {tail}")
print(f"original source reproduces the on-chain runtime ({len(orig)//2} bytes + {len(tail)//2} bytes of immutables)")
a = json.load(open(f"{tmp}/orig.layout.json"))
b = json.load(open(f"{tmp}/patched.layout.json"))
if a != b:
    sys.exit("the storage layout changed")
print("storage layout unchanged")
def abi(p):
    return sorted(json.dumps(e, sort_keys=True) for e in json.load(open(p)))
if abi(f"{tmp}/orig.abi.json") != abi(f"{tmp}/patched.abi.json"):
    sys.exit("the external ABI changed")
print("external ABI unchanged")
open(out, "w").write("0x" + patched + tail + "\n")
print(f"wrote {out} ({len(patched)//2 + len(tail)//2} bytes)")
EOF
