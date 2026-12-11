#!/usr/bin/env python3
"""Build the patched runtime of the DAO Maker vesting implementation.

The implementation 0xF17CA0E0F24A5FA27944275Fa0ceDec24Fbf8eE2 (the logic every SHO
vesting clone delegatecalls) has no verified source on Etherscan, so the fix cannot be
written in Solidity and recompiled. It is applied to the deployed runtime instead, as
the smallest bytecode edit that is equivalent to adding one line at the top of init():

    require(!hasInitialized, "Vesting: already initialized");

The contract already keeps that flag: init() sets slot 6 byte 0 (`hasInitialized`,
getter 0x0803fac0) and addWhitelistedUsers() requires it, but init() itself never
checks it. The edit:

  1. Appends a guard stub after the original code (behind 32 STOP bytes, so no PUSH
     at the end of the original code can swallow the stub's JUMPDEST):
         JUMPDEST
         SLOAD(6) & 0xff          ; hasInitialized
         ISZERO
         JUMPI -> 0x02be          ; not initialized: continue into the original init()
         REVERT Error("Vesting: already initialized")
  2. Repoints the dispatcher entry for init(uint256,uint256[],uint256[],address)
     (selector 0x84304ad7, `PUSH2 0x02be` at offset 0xf8) to the stub.

Nothing else changes: every original byte keeps its offset (so all jumps and
CODECOPY string offsets stay valid), no storage slot is added, and the external
interface is identical.

Usage (from the registry folder):  python3 patch/bytecode-patch.py
Reads the original runtime from anvil_state.json, writes
patch/runtime/0xf17ca0e0f24a5fa27944275fa0cedec24fbf8ee2.hex.
"""

import json
import os
import sys

IMPL = "0xf17ca0e0f24a5fa27944275fa0cedec24fbf8ee2"
INIT_SELECTOR = bytes.fromhex("84304ad7")
INIT_ENTRY = 0x02BE  # original init() ABI-decoding entry (JUMPDEST)
REASON = b"Vesting: already initialized"

here = os.path.dirname(os.path.abspath(__file__))
folder = os.path.dirname(here)

state = json.load(open(os.path.join(folder, "anvil_state.json")))
code = bytes.fromhex(state["accounts"][IMPL]["code"][2:])

# 1. Locate the dispatcher entry: DUP1? PUSH4 0x84304ad7 EQ PUSH2 0x02be JUMPI
needle = b"\x63" + INIT_SELECTOR + b"\x14\x61" + INIT_ENTRY.to_bytes(2, "big") + b"\x57"
hits = [i for i in range(len(code)) if code.startswith(needle, i)]
if len(hits) != 1:
    sys.exit(f"expected exactly one init() dispatcher entry, found {len(hits)}")
push2_arg = hits[0] + 1 + 4 + 1 + 1  # offset of the 2-byte jump target
assert code[INIT_ENTRY] == 0x5B, "0x02be must be a JUMPDEST"

# 2. Build the guard stub.
assert len(REASON) <= 32
stub_at = len(code) + 32
stub = bytearray()
stub += b"\x5b"                                    # JUMPDEST
stub += b"\x60\x06\x54"                            # PUSH1 6 SLOAD
stub += b"\x60\xff\x16"                            # PUSH1 0xff AND      -> hasInitialized
stub += b"\x15"                                    # ISZERO
stub += b"\x61" + INIT_ENTRY.to_bytes(2, "big")    # PUSH2 0x02be
stub += b"\x57"                                    # JUMPI               -> original init()
# revert Error(string): selector | offset 0x20 | length | reason
stub += b"\x7f" + bytes.fromhex("08c379a0") + bytes(28) + b"\x60\x00\x52"   # MSTORE(0, selector)
stub += b"\x60\x20\x60\x04\x52"                                             # MSTORE(4, 0x20)
stub += b"\x60" + bytes([len(REASON)]) + b"\x60\x24\x52"                    # MSTORE(0x24, len)
stub += b"\x7f" + REASON.ljust(32, b"\x00") + b"\x60\x44\x52"               # MSTORE(0x44, reason)
stub += b"\x60\x64\x60\x00\xfd"                                             # REVERT(0, 0x64)

patched = bytearray(code)
patched[push2_arg:push2_arg + 2] = stub_at.to_bytes(2, "big")
patched += bytes(32) + stub

out_dir = os.path.join(here, "runtime")
os.makedirs(out_dir, exist_ok=True)
out = os.path.join(out_dir, f"{IMPL}.hex")
with open(out, "w") as f:
    f.write("0x" + patched.hex() + "\n")
print(f"init() dispatcher entry at 0x{hits[0]:x}: jump target 0x{INIT_ENTRY:04x} -> 0x{stub_at:04x}")
print(f"original {len(code)} bytes, patched {len(patched)} bytes -> {os.path.relpath(out, folder)}")
