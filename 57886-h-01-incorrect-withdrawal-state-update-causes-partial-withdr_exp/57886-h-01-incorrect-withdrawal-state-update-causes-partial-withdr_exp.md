# Harmonix: a partial withdrawal clears isAcquired and strands the rest

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Harmonix Finance, Hyperliquid fund |
| **Finding** | Shieldify H-01, AuditVault 57886 |
| **Vulnerable code** | `FundContract._updateUserWithdrawal` |
| **Harm** | A depositor who takes 400 of an acquired 1000 is short the other 600. The second withdraw pays 0. The corrected update pays the 600, and a further withdraw pays 0 |
| **Chain** | local synthetic |

## TL;DR

`_updateUserWithdrawal` always sets `isAcquired = false`. A partial completion of 400 from an acquired 1000 leaves 600 shares in storage, but `_canCompleteWithdraw` now returns false. The second withdraw reverts and pays 0, so the depositor holds 400 and the fund still holds 600. The corrected function clears the flag only when the remaining shares are zero. That path pays 400 and then 600, and a further withdraw pays 0.

## The vulnerable code

```solidity
function _updateUserWithdrawal(
    address user,
    WithdrawData memory userWithdraw,
    uint256 _shares,
    uint256 withdrawAmount
) internal {
    userWithdraw.withdrawAmount -= withdrawAmount;
    userWithdraw.shares -= _shares;
    userWithdraw.isAcquired = false;
    withdrawals[user].withdrawAmount = userWithdraw.withdrawAmount;
    withdrawals[user].shares = userWithdraw.shares;
    // @> VULN: a partial withdrawal clears isAcquired even though shares remain
    withdrawals[user].isAcquired = false;
}
```

The fix is to assign `isAcquired = false` only when `userWithdraw.shares == 0`.

## Root cause

`acquireWithdrawalFunds` sets `isAcquired` so the user can complete. The completion helper then clears that flag on every call, including a partial one. Shares and `withdrawAmount` are reduced, so the position is still open, but the only gate that allows completion is now false. The leftover assets stay in the fund.

## Preconditions

The depositor has an acquired withdrawal of 1000 shares and 1000 assets. The fund holds 1000. The first completion requests 400. The second requests the remaining 600. Both calls are in the same transaction. `run()` does not warp.

## Attack walkthrough

1. The fund is minted 1000 and the withdrawal is stored with `isAcquired = true`.
2. The depositor withdraws 400. The gate passes.
3. `_updateUserWithdrawal` subtracts 400 from the shares and the amount, then sets `isAcquired = false`.
4. Storage now shows 600 shares, 600 assets, and `isAcquired == false`.
5. The second withdraw hits `require(_canCompleteWithdraw(msg.sender))` and reverts. The catch records 0.
6. The depositor's balance is 400. The fund still holds 600. `shortfall` is 600.

The control contract clears `isAcquired` only after the shares reach zero. The same 400 then 600 sequence pays both amounts. A third withdraw pays 0, and the fund balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Acquired withdrawal of 1000"] --> B["Depositor withdraws 400"]
    B --> C["VULN: isAcquired is cleared while 600 shares remain"]
    C --> D["Second withdraw of the remaining 600 reverts and pays 0"]
    D --> E["Depositor holds 400 and is short 600"]
    E --> F["Fund still holds the 600"]
    F --> G["Control pays the 600, then a further withdraw pays 0"]
```

## Impact

The depositor receives 400 of an acquired 1000. The other 600 cannot be completed, so that depositor is short 600 and those assets stay in the fund. Every later partial completion of the same open withdrawal hits the same cleared flag.

## Fix

**Keep isAcquired set until every share of the withdrawal is completed.** `_updateUserWithdrawal`
computes `isAcquired = shares == 0 ? false : true` after reducing the shares, and the mapping store
writes that value instead of `false`. That is the only code change: the storage layout, the
interface, `withdraw` and `_canCompleteWithdraw` are as before. This is the fix Harmonix shipped
([fundContract.sol L936](https://github.com/harmonixfi/core-smart-contract/blob/81e5710b0d0402e8e3f4c95de0626e162f3af34f/contracts/vaults/hyperliquid/fundContract.sol#L936)).

```diff
         userWithdraw.withdrawAmount -= withdrawAmount;
         userWithdraw.shares -= _shares;
-        userWithdraw.isAcquired = false;
+        userWithdraw.isAcquired = userWithdraw.shares == 0 ? false : true; // FIX: stays true while shares remain
         withdrawals[user].withdrawAmount = userWithdraw.withdrawAmount;
         withdrawals[user].shares = userWithdraw.shares;
-        // @> VULN: a partial withdrawal clears isAcquired even though shares remain
-        withdrawals[user].isAcquired = false;
+        // FIX: store the computed flag; it is cleared only once every share is withdrawn
+        withdrawals[user].isAcquired = userWithdraw.isAcquired;
```

**Why it stops the exploit.** The harm is the stranded remainder: after the 400 partial the flag
was cleared, the 600 withdraw failed `_canCompleteWithdraw`, and the fund kept 600. With the fix
the 400 partial leaves 600 shares and `isAcquired == true`, so the second withdraw passes the gate
and pays 600; that call takes the shares to 0 and only then clears the flag. The run's own check
that the flag was cleared after the partial (`require(stillAcquired == false)`) reverts with
`isAcquired was not cleared` and the run is rolled back. Replaying the same 400-then-600 sequence
on the patched contracts, the depositor holds 1000 and the fund holds 0.

**Provenance.** Shieldify's recommendation for H-01 is to clear `isAcquired` only when the
user's shares reach zero; the team's response is "Fixed" (fixes review commit `9fd411cb` of the
private `core-contracts` repo). The published
[harmonixfi/core-smart-contract](https://github.com/harmonixfi/core-smart-contract/blob/81e5710b0d0402e8e3f4c95de0626e162f3af34f/contracts/vaults/hyperliquid/fundContract.sol#L936)
contains that line in `_updateUserWithdrawal`. The same release also rounds tiny share remainders
to zero (`ShareMath.zeroIfTiny`) and sets a separate `isCollectNetworkCost` flag; those address
other findings and are not part of this patch. The PoC's reduced `FundContract` writes the struct
fields to the mapping one by one, so the store line takes the computed flag as well.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr.sol](patch/src/test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr.sol);
[test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr_patch.sol](test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_partialLeavesUserShort600` (control, original code) | PASS: first withdraw pays 400, second pays 0, 600 shares left with `isAcquired` false, fund keeps 600 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `isAcquired was not cleared`; the same 400-then-600 sequence pays 400 and 600, the depositor holds 1000, the fund 0, and the flag clears only at 0 shares |
| `test_patched_withdrawalsCloseAndPayExactly` (functionality) | PASS: a full 1000 withdrawal clears the flag and a further withdraw reverts with `not acquired`; three 100-share partials of a 300-share/500-asset position keep the flag until the last and pay exactly 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed fund. "Go to the fix" stops on the store that now keeps `isAcquired`
set while 600 shares remain.

## How to reproduce

```bash
cd 57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr_exp
forge test -vv
```

`run()` does not warp. The control test pays the remainder and then asserts the next withdraw pays 0.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md
- Reviewed tree: https://github.com/harmonixfi/core-contracts/blob/f02157aba919dcdd4a1133669361224108c5caef/contracts/vaults/hyperliquid/fundContract.sol
