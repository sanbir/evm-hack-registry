# RAAC: fee distribution safeTransfers 1000 RAAC into a Treasury that cannot withdraw it

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 RAAC locked in the Treasury. `withdraw` reverts `InsufficientBalance` |
| **Vulnerable contract** | `FeeCollector._processDistributions` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Direct token transfer skips `Treasury.deposit` |

## TL;DR

`_processDistributions` sends the treasury share with `raacToken.safeTransfer`. `Treasury.withdraw` spends only `_balances`, and `_balances` increases only inside `deposit()`. After a 1000 RAAC distribution the token balance is 1000 and the accounted balance is 0, so the withdraw of that 1000 reverts. Approving the Treasury and calling `deposit()` records the 1000 and the withdraw returns it.

## Background

CodeHawks contest `2025-02-raac` (3–24 February 2025), Regnum Aurum Acquisition Corp core contracts. The report is "Treasury Balance Tracking Bypass in FeeCollector" by nikikiki. The PoC log shows accounted balance 0, actual balance `1000000000000000000000`, and `InsufficientBalance` on withdraw.

## The vulnerable code

```solidity
function _processDistributions(uint256 totalFees, uint256[4] memory shares) internal {
    if (shares[3] > 0 && totalFees > 0) {
        // @> VULN: safeTransfer into Treasury skips deposit(), so the accounted balance stays 0
        raacToken.safeTransfer(treasury, shares[3]);
    }
}
```

The report's fix approves the Treasury and calls `treasury.deposit(address(raacToken), shares[3])`.

## Root cause

The Treasury's solvency check is an internal counter, not `balanceOf`. A raw ERC-20 transfer updates only the token. The fee admin is doing the intended distribution, and still cannot recover the tokens.

## Preconditions

- `FeeCollector.treasury` is the Treasury contract, not an EOA.
- 1000 RAAC has been collected into the FeeCollector.
- The fee admin calls `distributeCollectedFees`.

## Attack walkthrough

1. A payer sends 1000 RAAC into the collector with `collectFee`.
2. The admin distributes. `shares[3]` is the full 1000.
3. `safeTransfer` credits the Treasury. `getBalance(RAAC)` stays 0.
4. `withdraw(RAAC, 1000)` hits `InsufficientBalance` and reverts.
5. The Treasury still holds 1000 RAAC.
6. The control calls `deposit`. Accounted and actual balances are both 1000, and the withdraw pays the admin 1000.

## Diagrams

```mermaid
flowchart TD
    A["1000 RAAC is collected in FeeCollector"] --> B["distributeCollectedFees sets shares 3 to 1000"]
    B --> C["VULN safeTransfer skips Treasury.deposit"]
    C --> D["Token balance is 1000 and accounted balance is 0"]
    D --> E["withdraw reverts and the 1000 RAAC stays locked"]
    B --> F["Control approves and calls deposit"]
    F --> G["Control withdraw returns the 1000 RAAC"]
```

## Impact

The protocol's treasury cannot spend the 1000 RAAC that fee distribution just delivered. The tokens are not stolen by an outside caller. They are stuck. The control recovers the full 1000.

## Remediation

Replace the `safeTransfer` with `approve` plus `Treasury.deposit`, which is the change the report recommends for both `_processDistributions` and `emergencyWithdraw`.

## Fix

**Send the treasury share through Treasury.deposit instead of a raw transfer.** In
`_processDistributions` the collector now approves the Treasury for `shares[3]` and calls
`ITreasury(treasury).deposit(address(raacToken), shares[3])`. The two edited lines replace the
comment and the `safeTransfer`. Nothing else changes: no storage layout change, no interface
change, and `Treasury` is untouched.

```diff
     function _processDistributions(uint256 totalFees, uint256[4] memory shares) internal {
         if (shares[3] > 0 && totalFees > 0) {
-            // @> VULN: safeTransfer into Treasury skips deposit(), so the accounted balance stays 0
-            raacToken.safeTransfer(treasury, shares[3]);
+            raacToken.approve(treasury, shares[3]); // FIX: let the Treasury pull the share ...
+            ITreasury(treasury).deposit(address(raacToken), shares[3]); // ... through deposit(), which books it in _balances
         }
     }
```

**Why it stops the exploit.** The harm is a Treasury that holds 1000 RAAC while `_balances[RAAC]`
is 0, so `withdraw` reverts `InsufficientBalance`. With the fix, `deposit` pulls the 1000 RAAC
with `transferFrom` and adds it to `_balances` and `_totalValue` in the same call. After the
distribution both the token balance and `getBalance(RAAC)` are 1000 RAAC. The run's check that the
accounted balance stayed 0 (`require(... == 0, "accounted")`) reverts with `accounted` and the
whole run is rolled back. Replaying the same steps one by one, the Treasury books 1000 RAAC and
`withdraw` returns all 1000 RAAC.

**Provenance.** The report's recommendation (CodeHawks submission
[2864](https://codehawks.cyfrin.io/c/2025-02-raac/s/2864)): approve the Treasury and call
`treasury.deposit` in `_processDistributions` and `emergencyWithdraw`. No fix commit for the
audited `FeeCollector` was found. RAAC's later core-contracts snapshot
([GuardianOrg/RAAC-Core-Contracts-Bounty-Contest](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest))
redesigned fee delivery around an `IDistributionTarget` interface, and its `FeeCollector` docs warn
that falling back to a direct token transfer can lock funds in the target. Its `FeeCollector`
source is not in that snapshot. The patch uses the model `Token`'s plain `approve`, because the model
has no `safeApprove`. This model has no `emergencyWithdraw`, so only `_processDistributions`
changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r.sol](patch/src/test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r.sol);
[test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r_patch.sol](test/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_direct_transfer_locks_1000_raac_in_treasury` (control, original code) | PASS: Treasury holds 1000 RAAC, accounted balance 0, withdraw fails |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `accounted`; replayed step by step, the Treasury books 1000 RAAC and `withdraw` returns all 1000 |
| `test_patched_repeatedDistributionsAreAccounted` (functionality) | PASS: 600 + 400 RAAC rounds booked to 1000, allowance used up, empty distribution is a no-op, non-admin rejected, 250 RAAC partial withdraw |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed collector. "Go to the fix" stops on the `deposit` call that books the
treasury share.

## How to reproduce

```bash
cd 57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r_exp
forge test -vv
```

`test_exploit_direct_transfer_locks_1000_raac_in_treasury` asserts actual balance 1000 and accounted balance 0. `test_control_deposit_lets_the_treasury_withdraw_1000` asserts the withdraw pays 1000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57207-treasury-balance-tracking-bypass-in-feecollector-codehawks-r.md
- CodeHawks contest: https://codehawks.cyfrin.io/c/2025-02-raac
- Submission: https://codehawks.cyfrin.io/c/2025-02-raac/s/2864
