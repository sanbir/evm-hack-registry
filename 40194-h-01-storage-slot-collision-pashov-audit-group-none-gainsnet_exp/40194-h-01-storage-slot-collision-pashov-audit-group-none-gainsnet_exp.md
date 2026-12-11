# Gains — aggregator storage overwrites the OTC owner

> **Vulnerability classes:** vuln/access-control/proxy-storage-collision · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet_exp.sol](test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `gap[48]` is slot **602**, the OTC owner. The caller overwrites the owner and withdraws **1000** collateral |
| **Protocol** | Gains Network `PriceAggregatorStorage` / `OtcStorage` |
| **Vulnerable code** | `bytes32[2] jobIds` counted as 64 bits, so the struct at slot 551 overlaps slot 601 |
| **Bug class** | A two-slot miscount collides the aggregator tail with OTC storage |
| **Finding** | Pashov Audit Group — Gains Network, July 2024 · id 40194, H-01 |
| **Report** | [Gains Network security review, July](https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review-July.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.md) |
| **Status** | The report says shrink `__gap` to 39 or start `GLOBAL_OTC_SLOT` at 603. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`PriceAggregatorStorage` is placed at slot **551**. `jobIds` is `bytes32[2]`. That is two full slots, not the 64 bits the layout comment assumed. With a 49-word gap after the packed header and those two words, the struct occupies slots **551** through **602**.

`OtcStorage` starts at **601**. Its balance is slot **601** and its owner is slot **602**. Those are `gap[47]` and `gap[48]`. A Forge `vm.load` after writing the gap reads the same words back from slots 601 and 602.

The user deposits **1000**. The caller writes `gap[48]` to their own address, passes the owner check, and withdraws **1000**.

`run()` does not warp.

## The vulnerable code

```solidity
struct PriceAggregatorStorage {
    address linkUsdPriceFeed; // slot 551, packed with the next two fields
    uint24 twapInterval;
    uint8 minAnswers;
    bytes32[2] jobIds; // slots 552 and 553, not 64 bits
    uint256[49] __gap; // gap[47] is slot 601, gap[48] is slot 602
}

// @> VULN: gap[48] is slot 602, which is OtcStorage.owner
p.__gap[index] = value;
```

`GLOBAL_PRICE_AGGREGATOR_SLOT` is **551**. `GLOBAL_OTC_SLOT` is **601**. The fixed layout starts the OTC struct at **603**. The same `gap[48]` write then leaves the owner as the depositor, and the caller's withdraw reverts. The **1000** stays in the diamond.

## Root cause

The layout comment treats `bytes32[2]` as 64 bits that pack into the first slot. A `bytes32` does not pack into the 64 bits left beside an address, a `uint24`, and a `uint8`. The array takes the next two slots, and the gap is pushed onto the OTC struct.

## Preconditions

- Aggregator storage starts at **551** and OTC storage starts at **601**.
- The gap is 49 words after `jobIds`.
- A user has deposited **1000**, so slot 601 is **1000** and slot 602 is the user's address.
- The tail write is reachable in the same transaction as the withdraw.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. The user deposits **1000**. Slot 601 is **1000**. Slot 602 is the user.
2. The caller writes `gap[48]` with their own address. That store is slot **602**.
3. `withdraw` reads the OTC owner, sees the caller, and transfers **1000**.
4. The caller holds **1000**. The diamond's token balance is **0**.

Control: OTC storage starts at **603**. The same `gap[48]` write does not change the owner. `withdraw` reverts with `"owner"`. The diamond still holds **1000**.

## Diagrams

```mermaid
flowchart TD
  A["Aggregator struct starts at slot 551"] --> B["jobIds is two slots, not 64 bits"]
  B --> C["gap 48 lands on slot 602"]
  C --> D["Slot 602 is the OTC owner"]
  D --> E["User deposits 1000, owner is the user"]
  E --> F["Caller writes their address into gap 48"]
  F --> G["Caller withdraws 1000"]
```

## Impact

The depositor's **1000** collateral is withdrawn by the caller who overwrote the owner. The balance and the owner are the first two OTC slots, and both sit inside the aggregator's gap.

## Remediation

Shrink `__gap` so the struct ends at slot **600**, or start `GLOBAL_OTC_SLOT` at **603**. The control uses 603.

## Fix

**Shrink the aggregator's `__gap` so its struct ends at slot 600.** `__gap` goes from 49 to 47
words, so the struct counts `bytes32[2] jobIds` as the two slots it really takes: one packed
header slot, two `jobIds` slots and 47 gap words fill exactly slots 551 to 600. `GLOBAL_OTC_SLOT`
stays 601, `OtcStorage` and every function signature are unchanged. This is the option Gains
took: the live gTrade facets keep the OTC struct at 601 and size `PriceAggregatorStorage` to
50 slots.

```diff
         address linkUsdPriceFeed;
         uint24 twapInterval;
         uint8 minAnswers;
-        bytes32[2] jobIds;
-        uint256[49] __gap;
+        bytes32[2] jobIds; // 2 slots
+        uint256[47] __gap; // 1 + 2 + 47 = 50 slots: 551..600
     }
 
     function writeTail(uint256 index, uint256 value) external {
         PriceAggregatorStorage storage p = _agg();
-        // @> VULN: gap[48] is slot 602, which is OtcStorage.owner
+        // FIX: __gap ends at slot 600; index 47+ reverts instead of reaching OtcStorage at 601
         p.__gap[index] = value;
     }
```

**Why it stops the exploit.** The attack needs an aggregator word that is also the OTC owner
(slot 602). With 47 gap words the last one, `gap[46]`, is slot 600, so no aggregator index
reaches slot 601 or 602. The caller's `writeTail(48, …)` fails the array bounds check with
`Panic(0x32)`, the whole `run()` rolls back (the deposit included), and the depositor keeps the
**1000** collateral. Writes to every in-bounds gap word still work and leave the OTC balance and
owner untouched.

**Provenance.** Pashov's recommendation offers two options: reduce `__gap` by two (41 to 39 in
the audited code) or move `GLOBAL_OTC_SLOT` to 603. The gTrade repository and the fix-review
commits named in the report are private. The verified source of the deployed Gains diamond
facets on Arbitrum (for example
[GNSFeeTiers, 0x846e…f2fb](https://arbiscan.io/address/0x846ed80edc8395c8b105af58702dc559b6ddf2fb#code))
keeps `GLOBAL_OTC_SLOT = 601` and lays `PriceAggregatorStorage` out in exactly 50 slots with
`jobIds` as two of them, so Gains shrank the gap. The patch applies that option to this PoC's
49-word gap (49 to 47). The PoC's existing `DiamondFixed` control models the other option (OTC
at 603) and is left as it was.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.sol](patch/src/test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.sol);
[test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet_patch.sol](test/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_tail_write_moves_1000` (control, original code) | PASS: `gap[48]` overwrote the owner, the caller withdrew 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x32)`; the depositor keeps 1000, the owner is not overwritten, `withdraw` by the caller reverts with `owner` |
| `test_patched_aggregatorTailStaysInsideItsSlots` (aggregator gap) | PASS: `gap[0]` is slot 554, `gap[46]` is slot 600; after writing all 47 words the OTC balance is still 1000 and the owner the depositor |
| `test_patched_depositorCanWithdraw` (OTC still works) | PASS: the depositor deposits and withdraws their own 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Diamond. "Go to the fix" stops on the `writeTail(48, …)` call that
now reverts.

## Sources

- [AuditVault finding 40194](https://github.com/Auditware/AuditVault/blob/main/findings/40194-h-01-storage-slot-collision-pashov-audit-group-none-gainsnet.md)
- [Pashov Gains Network security review, July, H-01](https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review-July.md)

### Taxonomy

- `severity/high`
- `vuln/access-control/proxy-storage-collision`
- `vuln/logic/state-update`
