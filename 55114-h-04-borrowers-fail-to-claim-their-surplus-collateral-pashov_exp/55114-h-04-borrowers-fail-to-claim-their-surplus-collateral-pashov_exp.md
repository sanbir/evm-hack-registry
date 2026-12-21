# Roots — surplus collateral claim reverts and 6 stays in the staker

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Roots TroveManager |
| **Finding** | Pashov H-04, AuditVault 55114 |
| **Vulnerable code** | `claimCollateral` transfers the collateral token from the trove manager |
| **Harm** | 6 surplus collateral stays in the staker. The borrower receives 0. |
| **Chain** | local synthetic |

## TL;DR

A partial liquidation records `surplusBalances[borrower] = 6` but the collateral itself is staked. `claimCollateral` zeroes the record and then `transfer`s from the trove manager. The trove manager's balance is 0, so the transfer reverts and the whole claim rolls back. The 6 stays in the staker and the borrower receives nothing. Releasing the tokens with `staker.onWithdrawal` pays the borrower 6.

## The vulnerable code

```solidity
function claimCollateral(address receiver) external {
    uint256 claimableColl = surplusBalances[msg.sender];
    require(claimableColl > 0, "No collateral available to claim");
    surplusBalances[msg.sender] = 0;
    // @> VULN: the collateral is staked, so this transfer pulls from the TroveManager and reverts.
    collateralToken.transfer(receiver, claimableColl);
}
```

## Root cause

The surplus number is stored on the trove manager. The tokens are not. They were deposited into the staker. A plain ERC-20 transfer uses the caller's balance, which is the trove manager's, and that balance is 0.

## Preconditions

The borrower has a recorded surplus of 6. The staker holds those 6 tokens. The trove manager holds 0.

## Attack walkthrough

1. 6 collateral is minted to the staker. `addCollateralSurplus` records 6 for the borrower.
2. The borrower calls `claimCollateral`.
3. `transfer` from the trove manager reverts. The surplus record rolls back.
4. The staker still holds 6. The borrower holds 0.

The control calls `staker.onWithdrawal`, which transfers the 6 from the staker to the borrower.

## Diagrams

```mermaid
flowchart TD
    A["Staker holds 6, surplus record is 6"] --> B["Borrower calls claimCollateral"]
    B --> C["VULN: trove manager transfers a 0 balance"]
    C --> D["Call reverts and the 6 stays"]
    D --> E["onWithdrawal pays the borrower 6"]
```

## Impact

The liquidated borrower cannot collect surplus collateral. 6 tokens remain in the staker.

## Remediation

Withdraw the surplus from the staker, then send it to the borrower. Do not transfer it from the trove manager.

## Fix

**Withdraw surplus collateral from the Staker in claimCollateral.** `claimCollateral` calls `staker.onWithdrawal(receiver, claimableColl)` instead of `collateralToken.transfer`. That is the only change: the storage layout and the external interface stay as they are. `claimFixed` is unchanged. This is the call the deployed TroveManager uses ([0x72f65566C379c10B854031EdDc34731Ccf2189A4](https://berascan.com/address/0x72f65566C379c10B854031EdDc34731Ccf2189A4#code)).

```diff
     function claimCollateral(address receiver) external {
         uint256 claimableColl = surplusBalances[msg.sender];
         require(claimableColl > 0, "No collateral available to claim");
         surplusBalances[msg.sender] = 0;
-        // @> VULN: the collateral is staked, so this transfer pulls from the TroveManager and reverts.
-        collateralToken.transfer(receiver, claimableColl);
+        // FIX: the collateral is in the Staker, so withdraw it from there.
+        staker.onWithdrawal(receiver, claimableColl);
     }
```

**Why it stops the exploit.** `run()` mints 6 collateral to the staker and records a surplus of 6. On the original code `collateralToken.transfer` pulls from the trove manager, whose balance is 0, so the claim reverts, `stuck` stays 6, and `paid` stays 0. With the withdrawal the staker sends those 6 to the caller, so `claimed` is true. `run()` then hits `require(claimed == false, "claim should revert")`. That revert rolls the call back: the staker's balance is 0 and the caller's balance is 0. A direct `claimCollateral` of the same 6, without that check, pays the receiver 6 and leaves the trove manager at 0.

**Provenance.** The verified TroveManager at `0x72f65566C379c10B854031EdDc34731Ccf2189A4` on Berachain ([source](https://berascan.com/address/0x72f65566C379c10B854031EdDc34731Ccf2189A4#code)) zeroes `surplusBalances[msg.sender]` and then calls `staker.onWithdrawal(_receiver, claimableColl)`. `addCollateralSurplus` still only records the surplus. Pashov H-04's recommendation sentence says to withdraw the surplus when a position is liquidated ([Roots security review, 2025-02-09](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md)); the deployed function does it at claim time, which is the change this patch copies. The report's fixes-review commit `ce3f41d9d96211fdcd6fb4a68510fa8195c90637` is on `roots-fi/roots-core`, which is not public. The synthetic token uses `transfer` rather than `safeTransfer`, and the call uses this file's parameter name `receiver`.

**Verified with Foundry.** The patched copy is
[patch/src/test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov.sol](patch/src/test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov.sol);
[test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov_patch.sol](test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_surplus_claim_reverts_and_6_stays` (control, original code) | PASS: `stuck` 6e18, `paid` 0, `claimed` false |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claim should revert`; staker balance 0 and caller balance 0 after rollback |
| `test_patched_claimPaysRecordedSurplusFromStaker` (functionality) | PASS: a recorded 6e18 is paid from the staker and the trove manager stays at 0; a second claim reverts; of 10e18 staked, 6e18 is paid and 4e18 stays; `claimFixed` then pays the remaining 4e18; an uncredited caller moves nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed trove manager. "Go to the fix" stops on `staker.onWithdrawal(receiver, claimableColl)`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov.md
- Pashov report (Roots, 2025-02-09): https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md
- Blamed function: TroveManager `claimCollateral`, which `transfer`s collateral the finding says is held by the Staker.
