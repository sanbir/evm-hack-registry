# InfiniFi — a wiped unwinding bucket stores `slashIndex = 0` and locks withdrawals

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update · vuln/dos/lockup
>
> **Reproduction:** self-contained Foundry PoC, no fork and no cheatcodes. Full trace: [output.txt](output.txt). Synthetic: [test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.sol](test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1000 iUSD stays in `LockingController`; `withdraw` pays 0 |
| **Protocol** | InfiniFi |
| **Vulnerable contract** | `UnwindingModule.startUnwinding` / `applyLosses` |
| **Bug class** | Division by a slash index left at zero; locked funds cannot unwind |
| **Finding** | Spearbit (R0bert) — InfiniFi security review, March 2025 · #55055 |
| **Report** | [InfiniFi-Spearbit-Security-Review-March-2025.pdf](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.md) |
| **Audited code** | [InfiniFi-Labs/infinifi-protocol `UnwindingModule.sol`](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/master/src/locking/UnwindingModule.sol) — `startUnwinding` divides by `slashIndex`; `applyLosses` does not restore it |
| **Compiler** | solc 0.8.27, Cancun, via IR |

This is an audit finding, not a historical exploit. The PoC deploys a reduced module locally. Numbers below are from [output.txt](output.txt).

## TL;DR

`slashIndex` starts at `1e18` and is scaled down by losses. A loss that burns every receipt in the unwinding bucket stores `slashIndex = 0` and does not put it back. The user's still-locked receipts sit in `LockingController` (they were never in that bucket). `withdraw` calls `startUnwinding`, which does `uint256 rewardWeight = _rewardWeight.divWadDown(slashIndex)` and panics. The user receives 0 while the controller still holds 1000 iUSD. Restoring `slashIndex` to `1e18` when the bucket hits zero makes the same withdraw pay 1000 iUSD.

## The vulnerable code

`applyLosses` is the audited scaling formula. The reset the report recommends is absent:

```solidity
function applyLosses(uint256 _amount) external {
    if (_amount == 0) return;
    uint256 _totalReceiptTokens = totalReceiptTokens;
    receipt.burn(_amount);
    slashIndex = slashIndex.mulDivDown(_totalReceiptTokens - _amount, _totalReceiptTokens);
    totalReceiptTokens = _totalReceiptTokens - _amount;
    // FIX: if (totalReceiptTokens == 0) slashIndex = 1e18;
}
```

`startUnwinding` keeps the blamed call from the Spearbit write-up. The live tree names the local `userRewardWeight`; the expression is the same WAD division by `slashIndex`. solc via IR inlines `divWadDown`, so the opcode that panics is the body below, not the call line:

```solidity
function divWadDown(uint256 x, uint256 y) pure returns (uint256) {
    // @> VULN: slashIndex stays 0 after a full burn, so this division panics and withdraw never pays
    return (x * 1e18) / y;
}

uint256 rewardWeight = _rewardWeight.divWadDown(slashIndex);
```

`LockingController.withdraw` only transfers the locked balance after that call returns. A panic rolls the transfer back.

## Root cause

`slashIndex` is a scaling factor, not a balance. Burning the last unwinding receipt makes the numerator zero, so the stored index becomes zero. Every later unwind divides a positive reward weight by that index. Solidity 0.8 panics on division by zero, and there is no other path that moves the locked receipts out.

## Preconditions

- A user has locked receipts in `LockingController` (here, 1000 iUSD).
- The unwinding module holds its own receipt bucket (here, 250 iUSD) with `slashIndex = 1e18`.
- A loss burns that entire bucket. The user's locked receipts are a different balance and are not burned.

## Attack walkthrough

1. Seed the module with 250 iUSD and set `totalReceiptTokens` to match.
2. The user locks 1000 iUSD. `LockingController` balance is 1000 iUSD.
3. `applyLosses(250)` burns the bucket. `slashIndex` becomes 0. The controller still holds 1000 iUSD.
4. `withdraw` calls `startUnwinding`. The division panics. `paidOut` stays 0.
5. After the revert, the controller balance is still `1000000000000000000000` and the user balance is 0. See [output.txt](output.txt): `HARM locked iUSD wei: 1000000000000000000000`, `HARM paid to user: 0`, `HARM slashIndex: 0`.

## Control

`UnwindingModuleFixed.applyLosses` runs the same scaling, then sets `slashIndex = 1e18` when `totalReceiptTokens == 0`. The same `withdraw` then succeeds.

[output.txt](output.txt): `CONTROL slashIndex: 1000000000000000000`, `CONTROL user received: 1000000000000000000000`. The user receives the full 1000 iUSD and the controller balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["User locks 1000 iUSD in LockingController"] --> B["applyLosses burns the unwinding bucket"]
    B --> C["slashIndex is stored as 0 and not restored"]
    C --> D["withdraw calls startUnwinding"]
    D --> E["reward weight is divided by slashIndex"]
    E --> F{"slashIndex is 0"}
    F -->|yes| G["Division panics and withdraw reverts"]
    G --> H["Controller still holds 1000 iUSD and the user receives 0"]
    F -->|control resets it to 1e18| I["Same withdraw pays the user 1000 iUSD"]
```

## Impact

A full slash of the unwinding bucket freezes every position that still has to call `startUnwinding`. In this reduction that is 1000 iUSD: the tokens are in the controller, the user cannot withdraw them, and no one else receives them. The report rates this high because the locked balance has no alternate exit.

## Remediation

When `applyLosses` leaves `totalReceiptTokens == 0`, set `slashIndex = 1e18` before any further unwind. The report also notes that `totalRewardWeight` slopes have to be cleared across the same boundary, or the restored index will disagree with historical reward weight. The control in this PoC only demonstrates the index reset that unblocks `withdraw`.

## Fix

**Restore slashIndex to 1e18 when the unwinding bucket is empty.** `applyLosses` still scales `slashIndex` by the receipts that remain, then sets it back to `1e18` when `totalReceiptTokens` is 0. Storage layout and the external interface stay the same. `UnwindingModuleFixed`, the control that already did this reset, is unchanged.

```diff
         receipt.burn(_amount);
         slashIndex = slashIndex.mulDivDown(_totalReceiptTokens - _amount, _totalReceiptTokens);
         totalReceiptTokens = _totalReceiptTokens - _amount;
-        // FIX: if (totalReceiptTokens == 0) slashIndex = 1e18;
+        if (totalReceiptTokens == 0) slashIndex = 1e18;
```

**Why it stops the exploit.** `run()` still burns the 250 iUSD unwinding bucket, which stores `slashIndex` 0 for one assignment. The new line puts it back to `1e18` before `applyLosses` returns. `withdraw` then divides the user's reward weight by `1e18` and transfers the locked 1000 iUSD. `assertHarm` requires `slashIndex == 0`, so `run()` reverts with `slashIndex not zero` and the transaction does not leave 1000 iUSD in the controller. Replaying the same steps without that require pays the user `1000000000000000000000` wei and leaves the controller at 0.

**Provenance.** This is the reset in Spearbit's recommendation for finding 5.1.7 ([Cantina review](https://cantina.xyz/portfolio/d6c09146-05b0-4784-943e-17171b921edd)). The sample also says the reward-weight slopes have to be cleared, or the restored index disagrees with history. This reduction has no slope map, so only the index reset is applied. InfiniFi's commits `66182a3` and `06dca30` ([06dca303](https://github.com/InfiniFi-Labs/infinifi-contracts/commit/06dca303880581647f4908e5c28101c244b77c87)) pause `LockingController` when the unwinding bucket is wiped; that repository is private and the commit URL returns 404. Cantina's retest says the pause check can miss the wipe or revert. The public [`UnwindingModule.applyLosses`](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/master/src/locking/UnwindingModule.sol) still stores 0, and `LockingController` comments that a later upgrade is required because `slashIndex` stays 0. A pause would leave the 1000 iUSD locked, which is the harm this PoC measures.

**Verified with Foundry.** The patched copy is [patch/src/test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.sol](patch/src/test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.sol). [test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no_patch.sol](test/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no_patch.sol) runs the same `Exploit` against it.

```bash
cd 55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_reverts_while_controller_holds_N` (control, original code) | PASS: `slashIndex` 0, withdraw pays 0, controller still holds `1000000000000000000000` wei |
| `test_control_reset_slashIndex_pays_user_N` (original `UnwindingModuleFixed`) | PASS: `slashIndex` `1000000000000000000`, user receives `1000000000000000000000` wei |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: `run()` reverts `slashIndex not zero`; the same steps then pay the user `1000000000000000000000` wei and the controller balance is 0 |
| `test_patched_partialLossScalesAndWithdrawPays` (index still scales) | PASS: a 100 iUSD loss on a 250 iUSD bucket sets `slashIndex` to `600000000000000000` and withdraw still pays `1000000000000000000000` wei; after a full wipe the next partial loss scales from `1e18` again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same `run()` against the fixed module. "Go to the fix" stops on the assignment that sets `slashIndex` back to `1e18` when the bucket is empty.

## How to reproduce

```bash
cd 55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no_exp
forge test -vv
```

Offline. No RPC.

## Sources

- [AuditVault finding 55055](https://github.com/Auditware/AuditVault/blob/main/findings/55055-lock-of-user-funds-due-to-zero-slashindex-update-spearbit-no.md)
- [Spearbit report PDF, March 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf)
- [InfiniFi `UnwindingModule.sol`](https://github.com/InfiniFi-Labs/infinifi-protocol/blob/master/src/locking/UnwindingModule.sol) — `startUnwinding` and `applyLosses`
- Finding text: fixed in commits `66182a3` and `06dca30`, fix verified by Spearbit
