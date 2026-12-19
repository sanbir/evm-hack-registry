# Perennial BalancedVault — a second stale deposit pushes settlement one epoch later

> **Vulnerability classes:** vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Perennial BalancedVault |
| **Finding** | Sherlock 2023-05 H-1, AuditVault 19152 |
| **Vulnerable code** | `deposit` writes `_pendingEpochs[account] = epoch + 1` on every stale deposit |
| **Harm** | The user is short 50e18 shares against the global mint |
| **Chain** | local synthetic (audited pending-epoch write) |

## TL;DR

While an epoch is stale, a deposit is queued and `_pendingEpochs[account]` is set to `epoch + 1`. The global flywheel promotes that queue on the next epoch and mints it on the epoch after that. The user flywheel mints only once `epoch > _pendingEpochs[account]`.

A second stale deposit overwrites `_pendingEpochs`. The global side still mints the original assets at the earlier price. The user side waits one more epoch. Here the price goes from 1 to 2. Global supply becomes 100.5e18. The user receives 50.5e18. The gap is 50e18 shares.

The control does not move an existing pending epoch later. The same calls mint the user 101e18 shares at the epoch-3 price.

## The vulnerable code

Every stale deposit, including a second one for the same account, stores a new epoch.

```solidity
// @> VULN: a later stale deposit overwrites _pendingEpochs and pushes user settlement past the global mint.
lastPushed = scheduled;
_pendingEpochs[account] = scheduled;
```

`scheduled` is `epoch + 1`. The user is settled only when the current epoch is strictly greater:

```solidity
if (_pendingEpochs[account] != 0 && epoch > _pendingEpochs[account]) {
    _balanceOf[account] += _toShares(_pendingDeposits[account], price);
}
```

## Root cause

One epoch number stands for every pending deposit of the account. A later deposit replaces it. The global queue is not keyed by that number, so it still converts the original assets on the original schedule. Share price is read at settlement time. A higher price mints fewer shares for the same assets.

## Preconditions

The epoch is stale both times `deposit` is called, and anyone may deposit for the account. The first deposit is 100e18 in epoch 1. The second is 1e18 in epoch 2. Price is 1 through epoch 3 and 2 at epoch 4. Epoch changes are `settleGlobal` calls. No timestamp warp is required.

## Attack walkthrough

1. Epoch 1 is stale. The user deposits 100e18. `_pendingEpochs` is 2.
2. `settleGlobal` enters epoch 2 and stages that 100e18 for the next global mint.
3. Epoch 2 is stale. A 1e18 deposit for the same account sets `_pendingEpochs` to 3.
4. `settleGlobal` enters epoch 3 and mints 100e18 shares at price 1. The user is not settled, because 3 is not greater than 3.
5. `settleGlobal` enters epoch 4. Price is 2. The 1e18 dust mints 0.5e18 shares. Supply is 100.5e18.
6. The user settles. 101e18 assets at price 2 mint 50.5e18 shares.
7. Supply minus the user balance is 50e18. On the fixed vault the second deposit leaves the epoch at 2, and the user is minted 101e18 shares at price 1.

## Diagrams

```mermaid
flowchart TD
    A["Stale epoch 1: user deposits 100e18 and pending epoch is 2"] --> B["Global flywheel stages that 100e18"]
    B --> C["Stale epoch 2: a 1e18 deposit sets pending epoch to 3"]
    C --> D["Epoch 3 mints 100e18 shares at price 1"]
    D --> E["VULN: user settlement waits until epoch 4"]
    E --> F["Price is 2, so 101e18 assets mint 50.5e18 shares"]
    F --> G["Global supply is 100.5e18 and the user is short 50e18 shares"]
```

## Impact

The user receives 50.5e18 shares for assets the global flywheel turned into 100.5e18 shares. The difference is 50e18 shares with no holder. Later deposits and redemptions price against a total supply that is larger than the sum of balances.

## Remediation

Do not replace `_pendingEpochs[account]` with a later epoch when a pending deposit already exists. Keep the original epoch, or queue each deposit separately so a new one cannot delay an old one.

## Fix

**Keep an existing pending epoch instead of pushing it later.** `pushPendingEpoch` returns without writing when the account already has a pending epoch and the scheduled epoch is not earlier. The storage layout and the external interface stay as they are. `BalancedVaultFixed`, which the control test uses, is unchanged.

```diff
     function pushPendingEpoch(address account, uint256 scheduled) external {
         require(msg.sender == address(this), "only self");
-        // @> VULN: a later stale deposit overwrites _pendingEpochs and pushes user settlement past the global mint.
+        // Keep an earlier pending epoch. A later stale deposit must not delay user settlement.
+        if (_pendingEpochs[account] != 0 && scheduled >= _pendingEpochs[account]) return;
         lastPushed = scheduled;
         _pendingEpochs[account] = scheduled;
-        // FIX: keep an earlier pending epoch. Do not move it further out.
     }
```

**Why it stops the exploit.** The second stale deposit still adds 1e18 to the pending assets, but `_pendingEpochs` stays at 2. `settleAccount` in epoch 3 therefore converts 101e18 assets at price 1 into 101e18 shares. Global supply is 100.5e18. `run()` then computes `supplyAfter - sharesAfter`, which underflows, so the call reverts with Panic(0x11) and the whole run is rolled back. The vault is left at epoch 1 with 0 supply and 0 shares. Replaying the same deposits without that subtraction mints the user 101e18 against a 100.5e18 supply, so the user is not short 50e18.

**Provenance.** Sherlock 2023-05 H-1 ([issue 45](https://github.com/sherlock-audit/2023-05-perennial-judging/issues/45)) recommends a per-user queue, or allowing only one pending deposit at a time. The sponsor marked it Will Fix. The judging thread has no fix commit, and the contest snapshot of `BalancedVault.sol` still assigns `_pendingEpochs[account] = context.epoch + 1` on every stale deposit. This PoC's `BalancedVaultFixed` and its control already keep the earlier epoch and mint the user 101e18 at the epoch-3 price. The patch applies that rule in `pushPendingEpoch`, which is the function `new BalancedVault()` calls. A queue would price the 1e18 dust at epoch 4 and would not match that control. The dust is settled with the original deposit, so the user holds 101e18 against a 100.5e18 supply. The 50e18 shortfall from repricing the original 100e18 at price 2 does not occur.

**Verified with Foundry.** The patched copy is [patch/src/test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee.sol](patch/src/test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee.sol). [test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee_patch.sol](test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee_patch.sol) runs the same `Exploit` against it.

```bash
cd 19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_pushed_epoch_shorts_the_user_50e18_shares` (control, original code) | PASS: supply 100.5e18, user 50.5e18, gap 50e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with Panic(0x11); vault stays at epoch 1 with 0 supply and 0 shares. The same deposits then mint 101e18 shares against a 100.5e18 supply |
| `test_patched_staleDepositSettlesWithSupply` (functionality) | PASS: a 100e18 stale deposit mints 100e18 shares and 100e18 supply at epoch 3. A 40e18 plus 10e18 deposit in the same stale epoch keeps pending epoch 4. After epoch 5 both the user and the supply are 125e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the guard in `pushPendingEpoch` that returns instead of storing epoch 3.

## How to reproduce

```bash
cd 19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee_exp
forge test -vv
```

`test_pushed_epoch_shorts_the_user_50e18_shares` asserts the 50e18 gap. `test_control_keeps_the_epoch_and_mints_fair_shares` asserts the user receives 101e18 shares at the epoch-3 price.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee.md
- Sherlock issue: https://github.com/sherlock-audit/2023-05-perennial-judging/issues/45
- Audited deposit: https://github.com/sherlock-audit/2023-05-perennial/blob/main/perennial-mono/packages/perennial-vaults/contracts/balanced/BalancedVault.sol
