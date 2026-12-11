# Gains Network: updateStartReferrerFeeP rejects every in-range fee

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong.md -->
<!-- date: 2024-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The referrer is paid 1000 DAI of a 1000 DAI referral budget. The 50% cap would have paid 500 and left 500 in the pool |
| **Vulnerable contract** | `ReferralsUtils.updateStartReferrerFeeP` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (governance caller) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |

## TL;DR

The setter reverts when `_value <= MAX_START_REFERRER_FEE_P` and stores every larger value. The published cap is 50% (`5e9` on the `1e10` scale). Setting that cap reverts with `AboveMax`. Setting 100% (`1e10`) succeeds. `distributeReferralReward` then pays `budget * startReferrerFeeP / 1e10`, which is the entire 1000 DAI budget. The capped formula pays 500.

## The vulnerable code

```solidity
function updateStartReferrerFeeP(uint256 _value) external {
    require(msg.sender == gov, "gov");
    if (fixedMode) {
        if (_value > MAX_START_REFERRER_FEE_P) revert AboveMax();
    } else if (_value <= MAX_START_REFERRER_FEE_P) {
        revert AboveMax(); // @> VULN: in-range fees revert and above-cap fees are stored
    }
    startReferrerFeeP = _value;
}
```

The review's change is the comparison direction:

```diff
- if (_value <= MAX_START_REFERRER_FEE_P) revert AboveMax();
+ if (_value > MAX_START_REFERRER_FEE_P) revert AboveMax();
```

`MAX_START_REFERRER_FEE_P` in this reduction is `5e9` (50%) and `PRECISION` is `1e10`, matching gTrade's 1e10 percentage scale. The audited function is `internal` and is reached from the referrals facet.

## Root cause

The error name `AboveMax` describes the check that was intended. The operator is `<=`, so every value inside the cap, including the cap itself, takes the revert, and every value the cap was meant to reject is written. `startReferrerFeeP` is the fraction of the referral budget paid when referred volume is still zero.

## Preconditions

- Governance can call the setter. The bug is the bound, not an open function.
- The referrals contract holds a 1000 DAI referral budget.
- The referrer is a separate account from the pool.

## Attack walkthrough

1. Governance sets `MAX_START_REFERRER_FEE_P` (`5e9`). The call reverts.
2. Governance sets `PRECISION` (`1e10`). The inverted check accepts it.
3. `startReferrerFeeP` is `1e10`.
4. `distributeReferralReward(1000 ether)` computes `1000 * 1e10 / 1e10` and transfers 1000 DAI to the referrer.
5. The pool balance is 0.
6. The control accepts `5e9`, reverts on `1e10`, and pays the referrer 500 DAI.

## Diagrams

```mermaid
flowchart TD
    A["Governance sets the 50 percent cap"] --> B["VULN: value less than or equal to the cap reverts"]
    B --> C["Governance stores 100 percent"]
    C --> D["startReferrerFeeP is 1e10"]
    D --> E["Referrer is paid all 1000 DAI"]
    E --> F["Pool balance is 0"]
    B --> G["Control reverts only above the cap"]
    G --> H["Referrer is paid 500 and the pool keeps 500"]
```

## Impact

The referrer receives 1000 DAI. Half of that budget was supposed to stay in the referrals pool under the published cap. The same inverted comparison is reported on `updateReferralsOpenFeeP` in the same review. This run shows the start-referrer setter only.

## Fix

**Revert only when the start referrer fee is above the cap.** The comparison in
`updateStartReferrerFeeP` changes from `_value <= MAX_START_REFERRER_FEE_P` to
`_value > MAX_START_REFERRER_FEE_P`. Nothing else changes: the storage layout, the interface,
the `gov` check and the PoC's `fixedMode` branch are as before.

```diff
         if (fixedMode) {
             // FIX: reject values above the cap
             if (_value > MAX_START_REFERRER_FEE_P) revert AboveMax();
-        } else if (_value <= MAX_START_REFERRER_FEE_P) {
-            revert AboveMax(); // @> VULN: in-range fees revert and above-cap fees are stored
+        } else if (_value > MAX_START_REFERRER_FEE_P) {
+            revert AboveMax(); // FIX: only fees above the cap revert; in-range fees are stored
         }
         startReferrerFeeP = _value;
     }
```

**Why it stops the exploit.** The harm needs `startReferrerFeeP` above the 50% cap: the run
stores `1e10` (100%) and `distributeReferralReward(1000 ether)` then pays the referrer the whole
budget. With the fix, governance's `5e9` (the cap) is stored and `1e10` reverts `AboveMax`. The
run expects the cap write to fail before it stores 100%, so `require(capRejected)` reverts with
`the 50% cap was accepted` and the whole run is rolled back: the referrer is paid 0 and the pool
keeps its 1000 DAI. Governance's direct `updateStartReferrerFeeP(1e10)` also reverts `AboveMax`.
The most it can now store is the cap, and at the cap the referrer gets 500 DAI and the pool keeps 500.

**Provenance.** Pashov's recommendation is to change the comparison to `>`. The audited gTrade
repository is private, so the report's fixes-review commit (`7de3969`) cannot be read. The
verified `GNSReferrals` facet that the live gTrade diamond on Arbitrum
(`0xFF162c694eAA571f685030649814282eA457f169`) routes `updateStartReferrerFeeP` to,
[`0xa29e17587189a3C03953391D8910880Ec1d6F93C`](https://arbiscan.io/address/0xa29e17587189a3C03953391D8910880Ec1d6F93C#code),
ships `if (_value > MAX_START_REFERRER_FEE_P) revert IGeneralErrors.AboveMax();` in
`ReferralsUtils`. The patch flips the same operator in this PoC's vulnerable branch. The live
constant is on a percent scale (`100`), not the `5e9`-of-`1e10` scale this reduction uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong.sol](patch/src/test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong.sol);
[test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong_patch.sol](test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_above_cap_fee_pays_the_whole_budget` (control, original code) | PASS: 50% write reverts, `1e10` stored, referrer paid 1000 DAI, pool 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `the 50% cap was accepted`; referrer 0, pool 1000 DAI; `1e10` reverts `AboveMax`; at the cap the referrer is paid 500 DAI and the pool keeps 500 |
| `test_patched_inRangeFeesAreStoredAndPaid` (functionality) | PASS: `0`, `2e9` and `5e9` are stored, `5e9 + 1` and `1e10` revert `AboveMax`, non-gov reverts `gov`, 20% of a 100 DAI budget pays 20 DAI |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the comparison that now lets the 50%
cap through.

## How to reproduce

```bash
cd 37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong_exp
forge test -vv
```

`test_exploit_above_cap_fee_pays_the_whole_budget` asserts the 50% write reverts, 100% is stored, and the referrer receives 1000 DAI. `test_control_cap_is_accepted_and_100_percent_reverts` asserts the cap is stored, 100% reverts, and the referrer receives 500 DAI.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review-February.md
- Reviewed tree: https://github.com/GainsNetwork-org/gTrade-contracts/tree/725b997cfc632361a0e01b3d996f63bc09783e3c
- The review file is named February and was in the pashov repo before 2024-09, so the date marker is 2024-02.
