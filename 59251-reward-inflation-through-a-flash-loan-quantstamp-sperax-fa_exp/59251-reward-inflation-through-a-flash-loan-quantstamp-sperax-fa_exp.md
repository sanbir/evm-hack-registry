# Sperax Farms: same-block deposit + withdraw leaves the reward-weight snapshot inflated

> **Vulnerability classes:** reward-calculation, flash-loan, stale-snapshot
> **Reproduction:** faithful minimal reproduction — the vulnerable `Farm`/`Rewarder` logic is reproduced VERBATIM (the same-block `withdraw` that never reconciles the reward-weight snapshot is marked `@>`), deployed locally, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-farm.md -->

A flash-loan attacker claims **1,000,001 reward tokens** against a same-block-inflated reward snapshot while holding only **1 token of real stake** — the other 1,000,000 reward tokens are drained from the pool that honest stakers should have earned.

## Root cause

Sperax's `Rewarder`/`Farm` let a user `deposit` and `withdraw` in the **same block**. `deposit` snapshots the user's current staked balance as their reward-earning `weight` (calibration). `withdraw` decrements the staked balance but **does not reconcile the snapshot** — so the inflated `weight` recorded during a flash-loaned deposit survives the withdrawal and is used to compute rewards long after the tokens are gone.

```solidity
function deposit(uint256 amount) external {
    farmToken.transferFrom(msg.sender, address(this), amount);
    balanceOf[msg.sender] += amount;
    depositTs[msg.sender] = block.timestamp;
    _calibrate(msg.sender);           // snapshots the (flash-inflated) balance
}

function _calibrate(address user) internal {
    weight[user] = balanceOf[user];   // reward-earning weight = current balance
}

function withdraw(uint256 amount) external {
    if (sameBlockGuard) {
        require(block.timestamp > depositTs[msg.sender], "same-block deposit+withdraw");
    }
    balanceOf[msg.sender] -= amount;  // @> vulnerable: same-block withdraw, snapshot not reconciled
    farmToken.transfer(msg.sender, amount);
}

function pendingReward(address user) public view returns (uint256) {
    return weight[user] * REWARD_RATE / SCALE; // pays on the stale, inflated weight
}
```

## Why it's exploitable here

- **Attacker-controlled input:** the deposit `amount` is arbitrary and can be sourced from an atomic flash loan, so the transient balance (and therefore the snapshotted `weight`) is unbounded.
- **No guard:** nothing forbids `deposit` and `withdraw` in the same block, and `withdraw` never touches `weight`, so the inflated calibration is permanent.
- **Who funds the loss:** honest stakers — the attacker's inflated `weight` claims reward tokens out of the shared reward reserve that would otherwise accrue to real depositors.
- **Systemic reach:** any farm with a shared, snapshot-based reward reserve is drainable; the report notes it is most feasible against smaller farms where a single inflated snapshot dominates the pool.

## Attack path

```mermaid
flowchart TD
  A["Attacker deposits 1 real FARM token, weight = 1"]
  B["Flash-loan 1,000,000 FARM tokens"]
  C["deposit(1,000,000): _calibrate snapshots weight = 1,000,001"]
  D["withdraw(1,000,000) same block: balance restored, weight NOT reconciled"]
  E["Repay flash loan atomically"]
  F["Time passes, claim() pays 1,000,001 RWD on the stale weight"]
  G["Attacker nets 1,000,000 RWD stolen from honest stakers"]
  A --> B --> C --> D --> E --> F --> G
```

## Marked-line walkthrough (Playground)

1. **Line 126** — `_calibrate` sets `weight[user] = balanceOf[user]`; during the flash-loan deposit this records the huge transient balance as the reward-earning snapshot.
2. **Line 136** — VULN: the same-block `withdraw` decrements `balanceOf` but leaves the reward `weight` snapshot untouched, so it keeps the inflated value after the tokens leave.
3. **Line 141** — `pendingReward` multiplies the stale inflated `weight` by the rate, paying the attacker for stake they no longer hold.

## PoC

```bash
cd 59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa_exp
forge test -vv
```

The exploit test drives one atomic transaction — real stake `1`, flash loan `1,000,000` — and asserts the attacker EOA receives `1,000,001` RWD (a fair share is `1`, so `1,000,000` is stolen), while the fixed-variant control builds the same `Farm` with the deposit-timestamp guard enabled and the flash-loan `withdraw` reverts with `"same-block deposit+withdraw"`, unwinding the whole attack. Served at `/hacks/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa/`.

## Remediation

Record a deposit timestamp and forbid `withdraw`/`decreaseDeposit` in the same block as the `deposit`/`increaseDeposit` that set it. Because a flash loan is atomic (single block), the guarded withdraw reverts, the loan cannot be repaid, and the attack unwinds.

```solidity
function withdraw(uint256 amount) external {
+   require(block.timestamp > depositTs[msg.sender], "same-block deposit+withdraw");
    balanceOf[msg.sender] -= amount;
    farmToken.transfer(msg.sender, amount);
}
```

This is exactly the client's fix (commit `e1359d8`): a `depositTs` was added to the `Deposit` struct, updated in `deposit()` and `increaseDeposit()`, and validated in `withdraw()` and `decreaseDeposit()`.

## Fix

**Refuse a withdraw in the same block as the last deposit.** `withdraw()` now always requires
`block.timestamp > depositTs[msg.sender]`. The PoC's Farm already recorded `depositTs` on every
deposit and had this exact check, but only behind the `sameBlockGuard` flag, which the Exploit
sets to `false`; the patch makes the check unconditional. Nothing else changes: the storage
layout, the constructor and the interface stay as they were (`sameBlockGuard` is now unused).
This is the check Sperax shipped for this finding
([Demeter-Protocol commit e1359d8](https://github.com/Sperax/Demeter-Protocol/commit/e1359d81959883d4485f09e48e28afa970627d89)).

```diff
     function withdraw(uint256 amount) external {
-        if (sameBlockGuard) {
-            // FIX: forbid withdrawing in the same block as the deposit.
-            require(block.timestamp > depositTs[msg.sender], "same-block deposit+withdraw");
-        }
-        // Same-block withdraw is allowed and the reward `weight` is NOT
-        // reconciled, so the inflated calibration snapshot persists.
-        balanceOf[msg.sender] -= amount; // @> vulnerable: same-block withdraw, snapshot not reconciled
+        // FIX (Sperax e1359d8): no withdraw in the block of the last deposit, always
+        // (no longer behind the sameBlockGuard flag, which is now unused).
+        require(block.timestamp > depositTs[msg.sender], "same-block deposit+withdraw");
+        // A flash-loaned deposit cannot leave in its own block, so the loan cannot
+        // be repaid and the inflated `weight` snapshot is rolled back with it.
+        // Only a deposit made in an earlier block reaches this point.
+        balanceOf[msg.sender] -= amount;
         farmToken.transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** The attack only works if the borrowed 1,000,000 FARM can be
deposited, snapshotted and taken back out inside the flash loan, which is one block. The
flash deposit still sets `weight` to 1,000,001, but it also sets `depositTs` to the current
timestamp, so the `withdraw(1,000,000)` that follows reverts with `same-block deposit+withdraw`.
The loan cannot be repaid and the whole `run()` reverts, taking the inflated snapshot with it:
the attacker gets 0 RWD instead of 1,000,001. Replaying the same steps against a live patched
Farm, the attacker's weight stays 1 (its real stake), the lender keeps its 1,000,000 FARM, the
reward reserve keeps all 2,000,002 RWD, and a later claim pays the attacker and the honest
staker 1 RWD each.

**Provenance.** Quantstamp recommended a deposit timestamp in the `Deposit` struct and refusing
withdrawals and deposit decreases in the same block. Sperax shipped that in
[commit e1359d8](https://github.com/Sperax/Demeter-Protocol/commit/e1359d81959883d4485f09e48e28afa970627d89)
("Audit Fixes: QS-3"): `depositTs` is set in `deposit()` and `increaseDeposit()`, and
`_validateNotRecentDeposit` reverts with `WithdrawTooSoon` when `depositTs == block.timestamp`
in `withdraw()` and `decreaseDeposit()`. In the real `Farm.withdraw()` the call sits inside the
`isFarmActive()` branch, so a paused farm skips it. The PoC's Farm has no `decreaseDeposit`
or pause, so the patch puts the check at the top of `withdraw()`. It keeps the PoC's revert
string instead of the custom error; the condition is equivalent because `depositTs` is never in
the future.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa.sol](patch/src/test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa.sol);
[test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa_patch.sol](test/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-fa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reward_inflation_flash_loan` (control, original code) | PASS: attacker claims 1,000,001 RWD on 1 FARM of real stake, 1,000,000 RWD stolen; honest staker gets 1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `same-block deposit+withdraw`, 0 RWD claimed; on a live patched Farm the attacker's weight stays 1, reserve keeps 2,000,002 RWD, later claims pay 1 RWD each |
| `test_patched_depositWithdrawInLaterBlock` (functionality) | PASS: a 10 FARM deposit cannot be withdrawn in its own block; one block later it claims 10 RWD and withdraws 4 then 6 FARM; a new deposit resets the timer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Farm. "Go to the fix" stops on the `withdraw` check that now
reverts inside the flash loan.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59251-reward-inflation-through-a-flash-loan-quantstamp-sperax-farm.md
- Quantstamp report (Sperax Farms): https://certificate.quantstamp.com/full/sperax-farms/e6f8e3b1-d55d-4c05-91da-30d4a4bb7633/index.html
- Fix commit: `e1359d81959883d4485f09e48e28afa970627d89`
