#!/bin/bash
# Rebuilds patch/runtime/0x7eba33c7a0e555d115277ba4af04dfbb4f4fa70c.hex from patch/src/SKYDAO.sol
# with the on-chain compiler settings of SKYDAO (sources/SKYDAO_7eBa33/_meta.json):
# solc v0.8.20, optimizer off, default EVM version. The contract has no immutables, so the
# runtime is used as compiled. Compiling sources/SKYDAO_7eBa33/SKYDAO.sol the same way gives
# the deployed runtime byte for byte apart from the trailing metadata hash.
#
#   SOLC=/path/to/solc-0.8.20 patch/build-runtime.sh     (run from the PoC folder)
set -euo pipefail
cd "$(dirname "$0")/.."
SOLC="${SOLC:-$HOME/Library/Application Support/svm/0.8.20/solc-0.8.20}"
"$SOLC" --version | grep -q "0.8.20+commit.a1b79de6" || { echo "need solc 0.8.20+commit.a1b79de6" >&2; exit 1; }
RT=$("$SOLC" --bin-runtime patch/src/SKYDAO.sol 2>/dev/null | awk '/:SKYDAO =/{f=1;next} f&&/Binary/{getline; print; exit}')
[ -n "$RT" ] || { echo "compile failed" >&2; exit 1; }
printf '0x%s\n' "$RT" > patch/runtime/0x7eba33c7a0e555d115277ba4af04dfbb4f4fa70c.hex
echo "wrote patch/runtime/0x7eba33c7a0e555d115277ba4af04dfbb4f4fa70c.hex ($(( ${#RT} / 2 )) bytes)"
