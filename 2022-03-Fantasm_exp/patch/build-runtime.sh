#!/bin/bash
# Builds patch/runtime/0x880672ab1d46d987e5d663fc7476cd8df3c9f937.hex from patch/src/contracts/Pool.sol.
#
# The Fantasm Pool has no verified source in the Playground bundle (Fantom, chain 250, is not
# served by Etherscan V2 and FTMScan is gone). Its source is the protocol's own repository,
# FantasmFinance/fantasm-contracts, contracts/Pool.sol at commit 38d243b5 (the same blob since
# the Feb 26 2022 "new contracts" commit, before the Mar 9 exploit). This script:
#   1. downloads that Pool.sol, its local imports and the npm dependencies pinned by the repo's
#      package-lock.json (@openzeppelin/contracts 4.5.0, @uniswap/v2-periphery 1.1.0-beta.0);
#   2. compiles it with the repo's hardhat settings (solc 0.8.4, optimizer on, 200 runs) and
#      checks that the executable bytecode equals the deployed runtime in anvil_state.json
#      (only the CBOR metadata hash may differ);
#   3. compiles patch/src/contracts/Pool.sol the same way and writes its runtime to
#      patch/runtime/<pool>.hex, which test/Fantasm_patch.sol etches over the Pool.
#
# Needs network access (GitHub, npm), forge, node, python3.
# Run from the PoC folder:  bash patch/build-runtime.sh
set -euo pipefail
export PATH="$HOME/.foundry/bin:$PATH"

HERE="$(cd "$(dirname "$0")/.." && pwd)"
POOL=0x880672ab1d46d987e5d663fc7476cd8df3c9f937
COMMIT=38d243b575fbd0b55513cf0d7c1b848c7bf044f5
RAW="https://raw.githubusercontent.com/FantasmFinance/fantasm-contracts/$COMMIT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/deps" "$WORK/proj/contracts/interfaces" "$WORK/proj/contracts/libs" "$WORK/proj/node_modules/@openzeppelin" "$WORK/proj/node_modules/@uniswap"
for f in contracts/Pool.sol contracts/interfaces/IXftm.sol contracts/interfaces/IFantasm.sol \
         contracts/interfaces/IMasterOracle.sol contracts/interfaces/IWETH.sol contracts/libs/WethUtils.sol; do
  curl -fsSL "$RAW/$f" -o "$WORK/proj/$f"
done
cp "$WORK/proj/contracts/Pool.sol" "$WORK/Pool.orig.sol"

(cd "$WORK/deps" && npm pack --silent @openzeppelin/contracts@4.5.0 @uniswap/v2-periphery@1.1.0-beta.0 >/dev/null)
mkdir -p "$WORK/oz" "$WORK/uni"
tar xzf "$WORK/deps/openzeppelin-contracts-4.5.0.tgz" -C "$WORK/oz"
tar xzf "$WORK/deps/uniswap-v2-periphery-1.1.0-beta.0.tgz" -C "$WORK/uni"
mv "$WORK/oz/package" "$WORK/proj/node_modules/@openzeppelin/contracts"
mv "$WORK/uni/package" "$WORK/proj/node_modules/@uniswap/v2-periphery"

cat > "$WORK/proj/foundry.toml" <<'EOF'
[profile.default]
src = 'contracts'
out = 'out'
libs = ['node_modules']
solc_version = '0.8.4'
optimizer = true
optimizer_runs = 200
evm_version = 'istanbul'
remappings = ['@openzeppelin/=node_modules/@openzeppelin/', '@uniswap/=node_modules/@uniswap/']
EOF

runtime() { node -e 'console.log(require(process.argv[1]).deployedBytecode.object)' "$WORK/proj/out/Pool.sol/Pool.json"; }

# 1) original source == deployed code
(cd "$WORK/proj" && forge build --skip test --offline >/dev/null 2>&1 || forge build --skip test >/dev/null)
runtime > "$WORK/orig.hex"
python3 - "$HERE/anvil_state.json" "$POOL" "$WORK/orig.hex" <<'EOF'
import json, sys
state, pool, mine = sys.argv[1], sys.argv[2], sys.argv[3]
on = json.load(open(state))["accounts"][pool]["code"].lower().removeprefix("0x")
me = open(mine).read().strip().lower().removeprefix("0x")
def code_only(h):
    # drop the CBOR metadata (its length is the last 2 bytes) and any trailing padding
    while h.endswith("00") and not h.endswith("0033"):
        h = h[:-2]
    n = int(h[-4:], 16)
    return h[: -(n + 2) * 2]
a, b = code_only(on), code_only(me)
if a != b:
    sys.exit(f"original Pool.sol does NOT reproduce the deployed runtime ({len(a)//2} vs {len(b)//2} bytes)")
print(f"original Pool.sol reproduces the deployed runtime: {len(a)//2} bytes of code identical (metadata hash aside)")
EOF

# 2) patched source -> runtime
cp "$HERE/patch/src/contracts/Pool.sol" "$WORK/proj/contracts/Pool.sol"
(cd "$WORK/proj" && forge build --skip test --offline >/dev/null 2>&1 || forge build --skip test >/dev/null)
runtime > "$HERE/patch/runtime/$POOL.hex"
echo "wrote patch/runtime/$POOL.hex ($(( ($(wc -c < "$HERE/patch/runtime/$POOL.hex") - 3) / 2 )) bytes)"

# 3) fix.diff
diff -U3 --label a/contracts/Pool.sol --label b/contracts/Pool.sol "$WORK/Pool.orig.sol" "$HERE/patch/src/contracts/Pool.sol" > "$HERE/patch/fix.diff" || true
echo "wrote patch/fix.diff"
