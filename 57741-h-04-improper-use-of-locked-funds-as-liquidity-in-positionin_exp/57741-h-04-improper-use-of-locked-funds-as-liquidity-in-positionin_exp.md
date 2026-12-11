# Hyperhyper — call payout spends buyToken locked for a put

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Hyperhyper |
| **Finding** | Pashov Audit Group H-04, AuditVault 57741 |
| **Vulnerable code** | `PositionInteractionFacet._payout` |
| **Harm** | 1000 buyToken locked for a put is paid to a call. The locker withdraws 0. |
| **Chain** | local synthetic |

## TL;DR

A put locks 1000 buyToken in the pool. A call is then exercised for a pnl of 1000. `_payout` treats `rewardsByToken[buyToken].totalRewards` as the buyToken it may spend. That figure is 0, so it asks for a swap of the shortfall. The swap creates no buyToken. The function still transfers `pnl` out of the pool balance. That balance is the put lock. The call holder receives 1000. The locker's withdraw sees an empty pool and returns 0. The control pays a call only from `balance - lockedBuy`, so the same exercise pays 0 and the locker withdraws 1000.

## The vulnerable code

```solidity
function _payout(uint8 opType, uint256 pnl) internal returns (uint256) {
    uint256 availablePayoutToken = totalRewards; // rewardsByToken[buyToken].totalRewards
    if (opType == CALL && availablePayoutToken < pnl) {
        uint256 swapOut = pnl - availablePayoutToken;
        _swapAssetToAsset(swapOut);
    }
    poolAmount = poolAmount - pnl;
    // @> VULN: pnl is paid from pool buyToken, which includes funds locked for puts.
    token.transfer(msg.sender, pnl);
    return pnl;
}
```

The report's body is the same shape: read `totalRewards`, swap `pnl - available` when that is short, then `poolAmount[buyToken] -= pnl` and `_doTransferOut(buyToken, msg.sender, pnl)`. Nothing subtracts `lockedUSD` / the buyToken reserved for puts. `totalRewards` is not free liquidity. Rewards are already allocated by index even when they have not been claimed, and in this run the reward balance is 0 while the token balance is entirely locked.

## Root cause

The payout's notion of "available buyToken" is the reward accumulator, not `balanceOf(buyToken) - lockedBuy`. After the swap (which adds nothing here), the transfer uses the raw pool balance. Locked put collateral is part of that balance, so it is spent as if it were free liquidity for the call.

## Preconditions

The pool holds 1000 buyToken, all of it `lockedBuy` for one put. `totalRewards` is 0. A call is exercised with `pnl` of 1000. No free underlying is available to swap. One transaction.

## Attack walkthrough

1. The locker deposits 1000 buyToken. `lockedBuy` is 1000 and the pool balance is 1000.
2. `exerciseCall(1000)` reads `totalRewards` of 0, so it requests a swap of 1000. `lastSwap` is 1000 and no tokens are minted.
3. The pool transfers 1000 buyToken to the call holder and decreases `poolAmount` by 1000.
4. The locker calls `withdrawLocked`. The pool balance is 0, which is less than `lockedBuy`, so the function returns 0.
5. The call holder holds 1000. The locker holds 0. `lockedBuy` is still accounted as 1000, but the tokens are gone.

The control caps the call payment at `balanceOf(buyToken) - lockedBuy`. That free balance is 0, so the call receives 0. The locker then withdraws 1000 and the pool is empty because of that withdraw, not because the call took the lock.

## Diagrams

```mermaid
flowchart TD
    A["Put locks 1000 buyToken"] --> B["Call exercised for pnl 1000"]
    B --> C["totalRewards is 0, swap produces nothing"]
    C --> D["VULN: transfer pays 1000 from the pool balance"]
    D --> E["Call holder receives the locked 1000"]
    E --> F["Locker withdraw returns 0"]
```

## Impact

The put locker cannot withdraw 1000 buyToken. Those tokens were pulled into the call payout. The lock accounting is unchanged at 1000, so the books still say the locker is owed funds the pool no longer holds.

## Remediation

Do not pay a call from buyToken that is locked for puts. Spend only `balance - locked`, and swap unlocked underlying when that is short. Do not treat `totalRewards` as idle inventory.

## Fix

**Pay a call only from buyToken that is not locked for puts.** `_payout` now measures the buyToken
it may spend as `balanceOf(pool) - lockedBuy` instead of `totalRewards`, still asks the swap for
any shortfall, and then requires the unlocked balance to cover `pnl` before the transfer. Two lines
change; the storage layout and the external interface stay the same.

```diff
     function _payout(uint8 opType, uint256 pnl) internal returns (uint256) {
-        uint256 availablePayoutToken = totalRewards;
+        uint256 availablePayoutToken = token.balanceOf(address(this)) - lockedBuy;
         if (opType == CALL && availablePayoutToken < pnl) {
             uint256 swapOut = pnl - availablePayoutToken;
             _swapAssetToAsset(swapOut);
         }
         poolAmount = poolAmount - pnl;
-        // @> VULN: pnl is paid from pool buyToken, which includes funds locked for puts.
+        require(token.balanceOf(address(this)) - lockedBuy >= pnl, "payout exceeds unlocked buyToken");
         token.transfer(msg.sender, pnl);
         return pnl;
     }
```

**Why it stops the exploit.** The attack needs `token.transfer` to send `pnl` out of a balance that
is entirely the put lock. With the fix the unlocked balance is 1000 - 1000 = 0, the swap adds no
buyToken, and the `require` reverts with `payout exceeds unlocked buyToken` before the transfer.
The call holder receives nothing, the 1000 stays in the pool, and the locker then withdraws the
full 1000. A call that fits in the unlocked balance is still paid.

**Provenance.** Pashov's H-04 recommends tracking available and locked buyToken separately and
swapping the underlying instead of treating `totalRewards` as free liquidity
([report](https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md)).
The report states its fixes review was not completed, and the Hyperhyperfi/protocol repository is
not public, so no shipped fix could be checked. The patch applies that recommendation in this
model. It reverts when the unlocked balance is short; the PoC's control (`PoolSafe`) instead caps
the payout at the free balance, which would silently underpay the call holder.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin.sol](patch/src/test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin.sol);
[test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin_patch.sol](test/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pulls_locked_funds_into_the_call` (control, original code) | PASS: call paid 1000 from the lock, locker withdraws 0, `lockedBuy` still 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` and `exerciseCall(1000)` revert with `payout exceeds unlocked buyToken`; call holder gets 0, locker withdraws 1000 |
| `test_patched_callPaidFromUnlockedBalance` (functionality) | PASS: with 1000 locked and 500 free, a 300 call is paid, a 201 call reverts, a 200 call is paid, exactly 1000 is left |
| `test_patched_lockerWithdrawsPut` (functionality) | PASS: the locker withdraws its 1000 put |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the `require` that now reverts the call payout.

## How to reproduce

```bash
cd 57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57741-h-04-improper-use-of-locked-funds-as-liquidity-in-positionin.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Hyperhyper-security-review_2025-03-30.md
