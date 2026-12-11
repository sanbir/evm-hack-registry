# Nexus: DSRStrategy.deposit never approves DAI, so 1,000 DAI cannot reach sDAI

> **Vulnerability classes:** `vuln/logic/missing-allowance` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 DAI stuck in DSRStrategy. sDAI minted is 0 |
| **Vulnerable contract** | `DSRStrategy.deposit` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Missing ERC-20 approval before `sDAI.deposit` pulls DAI |

## TL;DR

`deposit` calls `sDAI.deposit(_value, address(this))` and does not approve DAI. sDAI moves DAI with `transferFrom`, so the call reverts. The strategy already holds 1,000 DAI from `fund()`, the quoted function has no idle-DAI withdraw, and the sDAI balance stays 0. Adding `DAI.approve(sDAI, _value)` before the deposit mints 1,000 sDAI and leaves the strategy with no DAI.

## Background

Pashov Audit Group, Nexus security review dated 2024-11-29, finding H-02. The review's diff is one approval line in front of `sDAI(DSR_DEPOSIT_ADDRESS).deposit`. This reduction uses that function body and an sDAI mock whose `deposit` pulls DAI one-for-one, which is the Pot/sDAI shape the missing approval breaks.

## The vulnerable code

```solidity
function deposit(uint256 _value) public returns (uint256) {
    sdai.deposit(_value, address(this)); // @> VULN: no DAI.approve(sDAI) before deposit, so the pull reverts
    return 100;
}
```

The report's fix:

```diff
 function deposit(uint256 _value) public returns (uint256) {
+    IERC20(DAI_ADDRESS).approve(DSR_DEPOSIT_ADDRESS, _value);
     sDAI(DSR_DEPOSIT_ADDRESS).deposit(_value, address(this));
     return 100;
 }
```

## Root cause

`sDAI.deposit` spends the caller's DAI allowance. The strategy is the caller and its allowance is 0, so every deposit reverts after the DAI has already been transferred into the strategy by a separate `fund`.

## Preconditions

- 1,000 DAI has been transferred into `DSRStrategy`.
- `deposit` is the only path that moves that DAI into sDAI. The quoted function does not send idle DAI back out.
- No privileged role is required to call `deposit`. It is public, as in the report.

## Attack walkthrough

1. The depositor funds 1,000 DAI into the strategy.
2. `deposit(1000)` calls `sDAI.deposit` with no approval.
3. sDAI's `transferFrom` reverts because the allowance is 0.
4. The strategy still holds 1,000 DAI. Its sDAI balance is 0.
5. The control approves DAI, `deposit` returns 100, and the strategy holds 1,000 sDAI.

## Diagrams

```mermaid
flowchart TD
    A["1000 DAI is funded into DSRStrategy"] --> B["deposit calls sDAI.deposit"]
    B --> C["VULN: DAI allowance is 0"]
    C --> D["transferFrom reverts"]
    D --> E["1000 DAI stays in the strategy"]
    E --> F["sDAI balance is 0"]
    B --> G["Control approves DAI first"]
    G --> H["Control holds 1000 sDAI"]
```

## Impact

1,000 DAI sits in the strategy and cannot be deposited into the DSR. No sDAI is minted, so the position earns nothing, and the quoted contract has no withdraw that returns the idle DAI. The control moves the same 1,000 DAI into 1,000 sDAI.

## Remediation

Approve DAI to the sDAI contract for `_value` immediately before `deposit`, as the review diff shows.

## Fix

**Approve DAI to sDAI before depositing.** `DSRStrategy.deposit` gains one line,
`dai.approve(address(sdai), _value)`, in front of `sdai.deposit`. Nothing else changes: the
storage layout, the interface and the return value are as before.

```diff
     function deposit(uint256 _value) public returns (uint256) {
-        sdai.deposit(_value, address(this)); // @> VULN: no DAI.approve(sDAI) before deposit, so the pull reverts
+        dai.approve(address(sdai), _value); // FIX: sDAI may now pull _value DAI from the strategy
+        sdai.deposit(_value, address(this));
         return 100;
     }
```

**Why it stops the exploit.** The harm is the 1,000 DAI left in the strategy because sDAI's
`transferFrom` spends a 0 allowance and the deposit reverts. With the approval in place,
`deposit(1000)` succeeds: sDAI pulls the 1,000 DAI, the strategy is credited 1,000 sDAI and the
allowance is spent back to 0. The run's check that the deposit reverted
(`require(depositReverted, "deposit must revert")`) fails, so the whole run reverts with
`deposit must revert` and no DAI is left stuck. Re-building the same state after the revert
(1,000 DAI funded into the strategy) and calling `deposit(1000)` leaves the strategy with 0 DAI
and 1,000 sDAI.

**Provenance.** Pashov Audit Group's recommendation for H-02
([Nexus review, 2024-11-29](https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md)):
`IERC20(DAI_ADDRESS).approve(DSR_DEPOSIT_ADDRESS, _value)` before `sDAI(DSR_DEPOSIT_ADDRESS).deposit`.
The report names a fixes-review commit (`df7a1d6`) in `Nexus-2023/NativeYield`, but that repository
is not public, so the shipped code could not be checked. The patch is the recommended line written
with this model's `dai` and `sdai` variables.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac.sol](patch/src/test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac.sol);
[test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac_patch.sol](test/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deposit_reverts_and_dai_sticks` (control, original code) | PASS: deposit reverts, 1,000 DAI stuck in the strategy, 0 sDAI |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deposit must revert`; on the same funded state `deposit(1000)` returns 100, the strategy holds 0 DAI and 1,000 sDAI, allowance back to 0 |
| `test_patched_partialDepositsMintExactAmounts` (functionality) | PASS: deposits of 400 then 600 DAI mint exactly 400 and 1,000 sDAI with no leftover allowance; depositing more DAI than the strategy holds still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed strategy. "Go to the fix" stops on the new `dai.approve` line in `deposit`.

## How to reproduce

```bash
cd 44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac_exp
forge test -vv
```

`test_exploit_deposit_reverts_and_dai_sticks` asserts the revert, a 1,000 DAI balance, and a 0 sDAI balance. `test_control_approve_mints_sdai` asserts the approval path returns 100 and mints 1,000 sDAI.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44982-h-02-lack-of-approval-before-depositing-dai-into-dsr-contrac.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/Nexus-security-review_2024-11-29.md
- Quoted function: `DSRStrategy.deposit`
