# A 100 rebase makes removal underflow, and 1,100 stays in the pool

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non.md -->
<!-- date: 2023-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,100 of the rebasing coin stays in the pool. The LP receives 0 |
| **Vulnerable contract** | `StablePool27687.removeLiquidity` (reduction of Curve `CurveStableSwapNG._transfer_out`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `stored_balances` is not increased when the coin rebases, so subtracting the live withdrawal underflows |

## TL;DR

The LP deposits 1,000. The coin rebases by 100. `stored_balances` is still 1,000 and the live balance is 1,100. Removal pays the live amount and then does `stored_balances -= 1100`. That underflows, the call reverts, and the LP receives nothing. The pool still holds 1,100. Syncing `stored_balances` up to the live balance before the subtraction pays the LP 1,100 and leaves the pool empty.

## Background

MixBytes, Curve StableSwap-NG. `stored_balances` is updated by the amount transferred in and the amount transferred out (`CurveStableSwapNG.vy` `_transfer_out`, the subtraction at the line the report points at). A positive rebase increases `balanceOf` and does not increase `stored_balances`. Withdrawal amounts are taken from the live balance. The stored balance is then reduced by that larger number and underflows. The pool is not upgradeable, so the tokens stay there. The report's ask is to account for the rebase when touching `stored_balances`.

## The vulnerable code

```solidity
value = live * burn / lpSupply;
coin.transfer(lp, value);
// @> VULN: stored_balances ignores the rebase. Subtracting the live withdrawal underflows, so the whole removal reverts.
storedBalances -= value;
```

## Root cause

Two balances are supposed to track the same coins. Only one of them sees the rebase. The subtraction assumes the stored figure is at least the live figure. After a positive rebase it is not.

## Preconditions

- The pool holds a rebasing coin and `stored_balances` was set from deposits only.
- The coin balance then increases without a transfer the pool recorded. Here the increase is 100 on a 1,000 deposit.
- An LP removes liquidity for their whole share.

## Attack walkthrough

1. Stored balance is 1,000 ([output.txt:9](output.txt)). Live balance is 1,100 ([output.txt:11](output.txt)).
2. Removal reverts. The pool still holds 1,100 ([output.txt:13](output.txt)). The LP received 0 ([output.txt:15](output.txt)).
3. Control syncs `stored_balances` to the live balance and pays 1,100 ([output.txt:17](output.txt)).
4. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    dep["LP deposits 1000 and stored_balances is 1000"] --> rebase["Coin rebases by 100 and the live balance is 1100"]
    rebase --> sub["Removal subtracts 1100 from stored_balances"]
    sub --> revert["The subtraction underflows and the call reverts"]
    revert --> ctrl["Control syncs stored_balances and pays 1100"]
```

## Impact

The LP cannot withdraw. 1,100, principal plus rewards, stays in a pool that cannot be upgraded. The control withdrawal pays the same 1,100 to the LP.

## Remediation

Before subtracting a live withdrawal from `stored_balances`, raise `stored_balances` to the live balance when the coin has rebated up. The stored figure has to include rewards or the subtraction cannot succeed.

## Fix

**Set stored_balances from the pre-transfer live balance.** `removeLiquidity` still reads `balanceOf` before the transfer and still pays `live * burn / lpSupply`. The stored update is now `storedBalances = live - value` instead of `storedBalances -= value`. The storage layout and the external interface, including the `syncRewards` constructor flag, are unchanged.

```diff
        value = live * burn / lpSupply;
        coin.transfer(lp, value);
-        // @> VULN: stored_balances ignores the rebase. Subtracting the live withdrawal underflows, so the whole removal reverts.
-        storedBalances -= value;
+        // Include the rebase: stored balance is the live balance minus the amount sent.
+        storedBalances = live - value;
        lpOf[lp] = 0;
        lpSupply -= burn;
```

**Why it stops the exploit.** The LP deposits 1,000 and the coin rebases by 100, so the live balance is 1,100 and `storedBalances` is still 1,000. The withdrawal pays 1,100. The old update did `1000 - 1100` and underflowed, the call reverted, and the pool kept 1,100. The new update sets `storedBalances` to `1100 - 1100`. The removal succeeds: the LP holds 1,100 and the pool is empty. `Exploit.run` still requires that the removal reverted, so it reverts with `reverted` and the whole run is rolled back. The patched replay's profit is 0.

**Provenance.** This is the fix Curve shipped in [5207bd1](https://github.com/curvefi/stableswap-ng/commit/5207bd1cf5d476652d8071d3a615c5af82fd5ceb) (14 Sep 2023, "mixbytes auditor comment. fix: gulp while transfer out; but gulp into stored_balances"). `_transfer_out` caches `balanceOf` before the transfer and assigns `stored_balances = coin_balance - _amount`, replacing `stored_balances -= _amount`, in `CurveStableSwapNG` and `CurveStableSwapMetaNG`. That commit's `test_rebase` donates tokens and then calls `remove_liquidity`, which must not revert. MixBytes recommended accounting for rebases and gave no sample. [cf74a886](https://github.com/curvefi/stableswap-ng/commit/cf74a8869218087fec7f3194c0b9673930094a93) (27 Nov 2023) keeps that assignment only when asset type 2 (rebasing) is in the pool; other pools transfer and then subtract. This reduction's coin is rebasing, so the patch always assigns. The `syncRewards` flag stays and is no longer what lets the withdrawal succeed. Raising `storedBalances` to the live balance and then subtracting, which the control path already does, leaves the same stored value on this positive rebase (`live - value`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non.sol](patch/src/test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non.sol);
[test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non_patch.sol](test/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non_patch.sol)
runs the same `Exploit` against it.

```bash
cd 27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_rebase_stuck` (control, original code) | PASS: stored 1000e18, live 1100e18, stuck 1100e18, LP received 0, control paid 1100e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reverted`; the same deposit and rebase then pay 1100e18, pool balance 0, `storedBalances` 0 |
| `test_patched_sharedRebaseAndPlainWithdrawal` (functionality) | PASS: two LPs each receive 1100e18 of a 200e18 rebase on 2000e18; a withdrawal with no rebase returns 1000e18; `syncRewards` true still pays 1100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on the assignment that sets `storedBalances` to the live balance minus the amount sent.

## How to reproduce

```bash
cd 27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non_exp
forge test -vv
```

## Sources

- AuditVault finding: [27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non](https://github.com/Auditware/AuditVault/blob/main/findings/27687-rebasing-rewards-will-get-stuck-on-the-contract-mixbytes-non.md)
- MixBytes, Curve StableSwap-NG: https://github.com/mixbytes/audits_public/blob/master/Curve%20Finance/StableSwapNG/README.md
- `CurveStableSwapNG.vy` `_transfer_out`, `stored_balances[i] -= _amount`, commit `8c78731`.
