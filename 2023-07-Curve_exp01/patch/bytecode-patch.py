#!/usr/bin/env python3
"""Build the patched runtime of the Curve pETH/ETH StableSwap logic contract.

The pool 0x9848482da3Ee3076165ce6497eDA906E66bB85C5 is an EIP-1167 proxy that
delegatecalls 0x6326DEbBAa15bCFE603d831e7D75f4fc10d9B43E, compiled with Vyper 0.2.15.
Its source is correct: add_liquidity, exchange, remove_liquidity,
remove_liquidity_imbalance and remove_liquidity_one_coin all carry
`@nonreentrant('lock')`. The bug is in the compiler. Vyper 0.2.15 / 0.2.16 / 0.3.0
(PR #2391) gave every `@nonreentrant` function its own storage slot instead of one
slot per key, so the five functions use lock slots 0, 1, 2, 3 and 4 and never see
each other's lock. Vyper 0.3.1 fixed the allocator (PR #2514): a key that was already
allocated reuses its slot, so every 'lock' function shares one slot.

This script applies that fix to the deployed runtime: the lock check, set and clear
of all five functions are pointed at slot 0, the slot the compiler gave the first
'lock' function (add_liquidity). Each function has exactly three lock sites:

    PUSH1 k SLOAD  PUSH2 0x447a JUMPI     ; revert if locked
    PUSH1 1 PUSH1 k SSTORE                ; lock
    PUSH1 0 PUSH1 k SSTORE                ; unlock before RETURN

Only the one-byte slot operand of PUSH1 k changes (k = 1..4 -> 0): 12 bytes, no byte
moves, so every jump target stays valid. The state variables keep their slots
(factory = 5, coins = 6-7, balances = 8-9, ...); slots 1-4 are simply no longer
used (they hold 0 on chain). Recompiling the source with Vyper >= 0.3.1 would give
the same lock behaviour but a different storage layout (one lock slot instead of
five), which cannot be placed over the live pool's storage.

Usage (from the registry folder):  python3 patch/bytecode-patch.py
Reads the original runtime from anvil_state.json, writes
patch/runtime/0x6326debbaa15bcfe603d831e7d75f4fc10d9b43e.hex and, when `cast` is on
PATH, patch/fix.diff (a before/after disassembly diff).
"""

import difflib
import json
import os
import shutil
import subprocess
import sys

LOGIC = "0x6326debbaa15bcfe603d831e7d75f4fc10d9b43e"
REVERT_DEST = 0x447A  # JUMPDEST PUSH1 0 DUP1 REVERT
SHARED_SLOT = 0  # the slot Vyper gave the first 'lock' function (add_liquidity)
FUNCS = ["add_liquidity", "exchange", "remove_liquidity", "remove_liquidity_imbalance", "remove_liquidity_one_coin"]

here = os.path.dirname(os.path.abspath(__file__))
folder = os.path.dirname(here)

state = json.load(open(os.path.join(folder, "anvil_state.json")))
code = bytes.fromhex(state["accounts"][LOGIC]["code"][2:])

assert code[REVERT_DEST:REVERT_DEST + 5] == bytes.fromhex("5b600080fd"), "0x447a must be JUMPDEST PUSH1 0 DUP1 REVERT"

patched = bytearray(code)
for k, fn in enumerate(FUNCS):
    check = bytes([0x60, k, 0x54, 0x61]) + REVERT_DEST.to_bytes(2, "big") + b"\x57"
    lock = bytes([0x60, 0x01, 0x60, k, 0x55])
    unlock = bytes([0x60, 0x00, 0x60, k, 0x55])
    sites = []
    for name, needle, operand in (("check", check, 1), ("lock", lock, 3), ("unlock", unlock, 3)):
        hits = [i for i in range(len(code)) if code.startswith(needle, i)]
        if len(hits) != 1:
            sys.exit(f"{fn}: expected exactly one {name} site for slot {k}, found {len(hits)}")
        sites.append(hits[0] + operand)
    # no other constant-slot access to slot k may exist (PUSH1 k SLOAD/SSTORE)
    all_k = [i for i in range(len(code) - 2) if code[i] == 0x60 and code[i + 1] == k and code[i + 2] in (0x54, 0x55)]
    if sorted(all_k) != sorted(s - 1 for s in sites):
        sys.exit(f"{fn}: slot {k} is accessed at {len(all_k)} sites, expected 3")
    for s in sites:
        patched[s] = SHARED_SLOT
    print(f"slot {k} ({fn}): sites at {', '.join(hex(s - 1) for s in sites)} -> slot {SHARED_SLOT}")

changed = sum(1 for a, b in zip(code, patched) if a != b)
assert changed == 12, f"expected 12 changed bytes, got {changed}"

out_dir = os.path.join(here, "runtime")
os.makedirs(out_dir, exist_ok=True)
out = os.path.join(out_dir, f"{LOGIC}.hex")
with open(out, "w") as f:
    f.write("0x" + patched.hex() + "\n")
print(f"{changed} bytes changed, {len(patched)} bytes -> {os.path.relpath(out, folder)}")

cast = shutil.which("cast")
if cast:
    def dis(b):
        r = subprocess.run([cast, "disassemble", "0x" + bytes(b).hex()], capture_output=True, text=True, check=True)
        return r.stdout.splitlines(keepends=True)

    diff = difflib.unified_diff(dis(code), dis(patched), f"a/{LOGIC}.asm", f"b/{LOGIC}.asm", n=3)
    header = (
        "# Bytecode-level patch of the Curve pETH/ETH StableSwap logic 0x6326debbaa15bcfe603d831e7d75f4fc10d9b43e\n"
        "# (Vyper 0.2.15; cast disassemble, before -> after). The Vyper source does not change.\n"
        "# Vyper 0.2.15 gave each @nonreentrant('lock') function its own lock slot: add_liquidity 0, exchange 1,\n"
        "# remove_liquidity 2, remove_liquidity_imbalance 3, remove_liquidity_one_coin 4. As Vyper 0.3.1 does\n"
        "# (one slot per key), all five now check, set and clear slot 0. Generated by patch/bytecode-patch.py.\n"
    )
    with open(os.path.join(here, "fix.diff"), "w") as f:
        f.write(header + "".join(diff))
    print("wrote patch/fix.diff")
else:
    print("cast not on PATH: patch/fix.diff not written")
