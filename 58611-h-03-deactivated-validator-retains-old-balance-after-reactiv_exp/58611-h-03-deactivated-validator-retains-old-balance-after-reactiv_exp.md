# Kinetiq: reactivated validator retains stale balance (underflow DoS)

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md -->

## Root cause

ValidatorManager.deactivateValidator creates a rebalance withdrawal for the validator's balance but never zeroes validatorData.balance nor subtracts it from totalBalance; OracleManager skips inactive validators, so the stale balance survives. After the withdrawn stake leaves the system (totalBalance correctly reduced) and the validator is reactivated, the routine oracle call totalBalance = totalBalance - oldBalance + balance subtracts the STALE 100e18 from a 40e18 totalBalance -> Solidity 0.8 underflow revert -> permanent DoS on updateValidatorPerformance/generatePerformance for that validator (100e18 of accounting bricked).

```solidity
        Validator storage val = _validators[_validatorIndex[validator] - 1];
        // Cache old balance for total balance update
        uint256 oldBalance = val.balance;
        // Update total balance
        totalBalance = totalBalance - oldBalance + balance; // @> VULN: subtracts the STALE stored balance; deactivateValidator never zeroed val.balance, so oldBalance exceeds the already-reduced totalBalance -> underflow revert
        val.balance = balance;
```

## Why it's exploitable here

ValidatorManager.deactivateValidator creates a rebalance withdrawal for the validator's balance but never zeroes validatorData.balance nor subtracts it from totalBalance; OracleManager skips inactive validators, so the stale balance survives. After the withdrawn stake leaves the system (totalBalance correctly reduced) and the validator is reactivated, the routine oracle call totalBalance = totalBalance - oldBalance + balance subtracts the STALE 100e18 from a 40e18 totalBalance -> Solidity 0.8 underflow revert -> permanent DoS on updateValidatorPerformance/generatePerformance for that validator (100e18 of accounting bricked).

## Attack path

```mermaid
flowchart TD
  S0["Setup: validator set membership"]
  S1["Setup: reactivation event declared"]
  S2["Setup: validator staked into total"]
  S3["Withdrawn stake leaves the system"]
  S4["Validator reactivated with stale balance"]
  H["ValidatorManager.deactivateValidator creates a rebalance wit"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L54** — Setup: validator set membership: Setup: an OZ-style AddressSet tracks validators and pending-rebalance membership.
2. **L109** — Setup: reactivation event declared: Setup: the manager emits ValidatorReactivated when a deactivated validator is brought back.
3. **L144** — Setup: validator staked into total: Setup: addValidator records a validator's balance and adds it to the global totalBalance.
4. **L167** — Withdrawn stake leaves the system: settleRebalanceWithdrawal finalizes a deactivated validator's withdrawal, correctly reducing totalBalance as the HYPE leaves.
5. **L208** — Validator reactivated with stale balance: reactivateValidator brings the validator back, but deactivateValidator never zeroed its stored balance.
6. **L252** — Oracle update underflows on stale balance: Root cause: the oracle update subtracts the stale stored oldBalance, which now exceeds the already-reduced totalBalance, causing a 0.8 underflow revert.
7. **L254** — Performance updates permanently bricked: The revert fires before val.balance is refreshed, so updateValidatorPerformance reverts forever for that validator — a permanent accounting DoS.

## Fix

**Zero the validator's stored balance when it is deactivated.** `deactivateValidator` now sets
`validatorData.balance = 0` right after it hands that balance to the rebalance withdrawal
request. One line changes; the storage layout, the interface and the other functions are
untouched.

```diff
         // Update state after withdrawal request
-        // NOTE (root cause): validatorData.balance is NEITHER zeroed NOR subtracted
-        // from totalBalance here, so the stale balance survives the deactivation.
+        // FIX: zero the stored balance; the withdrawal request now carries it
+        validatorData.balance = 0; // FIX: no stale balance survives the deactivation
 
         validatorData.active = false;
```

**Why it stops the exploit.** The DoS needs a reactivated validator whose stored balance is
larger than `totalBalance`: on the original code valA keeps its stale 100e18 while
`totalBalance` falls to 40e18, so `40e18 - 100e18 + 0` underflows. With the fix valA's stored
balance is 0 from the moment it is deactivated, so the same oracle update computes
`40e18 - 0 + 0 = 40e18` and succeeds. In the replayed run the exploit's own check that valA
still reports its old 100e18 fails, `run()` reverts with `balance should be stale after
deactivation`, and nothing is marked at the sink (0 HYPE instead of 100e18).

**Provenance.** Pashov Audit Group's recommendation for H-03
([report](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)):
zero the validator's balance on deactivation and subtract it from `totalBalance` when the
rebalance request is created. The report lists a fix-review commit (`48cfade` in
`kinetiq-research/lst`), but that repository is not public, so the shipped code could not be
checked. The patch applies only the zeroing half: in this reproduction `totalBalance` is reduced
when the withdrawal settles (`settleRebalanceWithdrawal` subtracts the pending amount), so also
subtracting at deactivation would count the withdrawal twice (in the PoC's run the later
`updateValidatorPerformance(valB, 40e18)` would itself underflow). With the patch,
`totalBalance` always equals the stored validator balances plus the pending withdrawals.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv.sol](patch/src/test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv.sol);
[test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv_patch.sol](test/58611-h-03-deactivated-validator-retains-old-balance-after-reactiv_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staleBalanceUnderflowDoS` (control, original code) | PASS: stale stored balance 100e18 > `totalBalance` 40e18, the oracle update reverts, 100e18 marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `balance should be stale after deactivation`, 0 marked at the sink; the same six steps replayed by hand end with the reactivated validator's update succeeding and `totalBalance` = 40e18 |
| `test_patched_deactivateReactivateKeepsAccounting` (lifecycle) | PASS: deactivate, settle, reactivate and re-fund a validator; `totalBalance` stays equal to stored balances plus pending withdrawals (320e18 → 220e18 → 270e18), the pending-rebalance and double-deactivation guards still hold |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the new
`validatorData.balance = 0` line inside `deactivateValidator`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58611-h-03-deactivated-validator-retains-old-balance-after-reactiv_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
