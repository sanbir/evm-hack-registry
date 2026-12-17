#!/bin/bash
# Build patch/runtime/0x786b374b5eef874279f4b7b4de16940e57301a58.hex for the forge-only patch.
#
# Curve's UnderlyingBurner is Vyper 0.2.8, which crypto-training's build-poc-patch.mjs cannot
# compile (solc only), so the patched runtime is built here with the burner's own compiler:
#   1. compile the verified source (sources/Vyper_contract_786b37/Vyper_contract.sol) and check
#      that it reproduces the burner's runtime in anvil_state.json. The on-chain code is the
#      compiler's runtime plus one trailing 0x00 byte (the deployer returns one byte more than
#      the runtime; it is never executed);
#   2. compile patch/src/Vyper_contract.vy the same way and write it, with the same trailing
#      byte, to patch/runtime/<burner>.hex;
#   3. check that the external ABI is unchanged (ignoring Vyper 0.2.x "gas" estimates). The patch adds only constants and an interface
#      method, so no storage slot is added or moved (Vyper 0.2.8 has no -f layout).
#
# Needs the official Vyper 0.2.8 binary
# (https://github.com/vyperlang/vyper/releases/tag/v0.2.8):
#   VYPER=/path/to/vyper.0.2.8+commit.069936f.<os> patch/build-runtime.sh     (from the PoC folder)
# Each compile takes about a minute.
set -euo pipefail
cd "$(dirname "$0")/.."
VYPER="${VYPER:-vyper}"
BURNER=0x786b374b5eef874279f4b7b4de16940e57301a58
ORIG=sources/Vyper_contract_786b37/Vyper_contract.sol
PATCHED=patch/src/Vyper_contract.vy
OUT=patch/runtime/$BURNER.hex
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ver="$("$VYPER" --version)"
case "$ver" in 0.2.8*) ;; *) echo "need Vyper 0.2.8, got $ver" >&2; exit 1 ;; esac

cp "$ORIG" "$TMP/orig.vy"
cp "$PATCHED" "$TMP/patched.vy"
"$VYPER" -f bytecode_runtime "$TMP/orig.vy" > "$TMP/orig.hex"
"$VYPER" -f bytecode_runtime "$TMP/patched.vy" > "$TMP/patched.hex"
"$VYPER" -f abi "$TMP/orig.vy" > "$TMP/orig.abi.json"
"$VYPER" -f abi "$TMP/patched.vy" > "$TMP/patched.abi.json"

mkdir -p patch/runtime
python3 - "$BURNER" "$TMP" "$OUT" <<'EOF'
import json, sys
burner, tmp, out = sys.argv[1:4]
st = json.load(open("anvil_state.json"))
accs = st.get("accounts", st)
def strip0x(h):
    h = h.strip().lower()
    return h[2:] if h.startswith("0x") else h
onchain = strip0x(next(v["code"] for k, v in accs.items() if k.lower() == burner))
def hexof(p):
    return strip0x(open(p).read())
orig, patched = hexof(f"{tmp}/orig.hex"), hexof(f"{tmp}/patched.hex")
if onchain != orig + "00":
    sys.exit("the verified source does not reproduce the on-chain runtime")
print(f"original source reproduces the on-chain runtime ({len(onchain)//2} bytes, incl. the trailing 0x00)")
def abi(p):  # Vyper 0.2.x adds a "gas" estimate to every entry; compare everything else
    return sorted(json.dumps({k: v for k, v in e.items() if k != "gas"}, sort_keys=True) for e in json.load(open(p)))
if abi(f"{tmp}/orig.abi.json") != abi(f"{tmp}/patched.abi.json"):
    sys.exit("the external ABI changed")
print("external ABI unchanged")
open(out, "w").write("0x" + patched + "00\n")
print(f"wrote {out} ({len(patched)//2 + 1} bytes)")
EOF
