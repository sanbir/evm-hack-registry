# Term Structure: borrowTokenFromGt spends a victim GT id

> **Vulnerability classes:** `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Attacker receives 80e8 debt tokens. The victim's GT owes that debt |
| **Vulnerable contract** | `Router.borrowTokenFromGt` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2025-02 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Missing `ownerOf(gtId) == msg.sender` check |

## TL;DR

A user approves the router for an existing GT id so the router can call `issueFtByExistedGt`. `borrowTokenFromGt` never checks that `msg.sender` owns that id. An attacker who holds XT front-runs the call, names themselves as recipient, and receives 80e8 debt tokens while the victim's position takes the debt.

## Background

Cantina's February 2025 Term Structure review, reported by Nyksx. The proof logs the attacker's debt balance moving from 0 to 8000000000. The fix, in pull requests 4 and 5, checks GT ownership.

## The vulnerable code

```solidity
(ERC20 ft, ERC20 xt,,,) = market.tokens();
uint128 debtAmt = uint128((borrowAmt * DECIMAL_BASE) / (DECIMAL_BASE - issueFtFeeRatio));
uint256 ftOutAmt = market.issueFtByExistedGt(address(this), debtAmt, gtId); // @> VULN: victim gtId, no owner check
```

```diff
+ require(gt.ownerOf(gtId) == msg.sender);
  uint256 ftOutAmt = market.issueFtByExistedGt(address(this), debtAmt, gtId);
```

## Root cause

The market checks that the router is approved for the GT. It does not see the original caller. The router, which does see the caller, never compares that caller with `ownerOf`.

## Preconditions

- The victim owns a GT and has approved the router for that id.
- The attacker holds enough XT to pair with the issued FT. Here that is 80e8, obtained by locking 100e8 of their own debt.
- `issueFtFeeRatio` is 0, so `debtAmt` equals `borrowAmt`.

## Attack walkthrough

1. The attacker mints 100e8 debt, spends it in `market.mint`, and receives XT. Their debt balance is back to 0.
2. The victim opens gtId 1 and approves the router.
3. The attacker calls `borrowTokenFromGt(attacker, market, 1, 80e8)`.
4. The router issues FT against the victim's GT. The victim's debt becomes 80e8.
5. The router pulls 80e8 XT from the attacker and burns FT plus XT.
6. The market mints 80e8 debt tokens to the attacker.

## Diagrams

```mermaid
flowchart TD
    A["Victim owns gtId 1 and approves the router"] --> B["Attacker holds XT from their own mint"]
    B --> C["Attacker calls borrowTokenFromGt with their own recipient"]
    C --> D["VULN issueFtByExistedGt adds debt to the victim GT"]
    D --> E["Router burns FT and the attacker XT"]
    E --> F["Attacker receives 80e8 debt tokens"]
```

## Impact

The attacker ends the call holding 80e8 debt tokens. gtId 1 is still owned by the victim and now records 80e8 of debt. The attacker did not post the victim's collateral.

## Remediation

Require `gt.ownerOf(gtId) == msg.sender` at the start of `borrowTokenFromGt`.

## Fix

**Reject `borrowTokenFromGt` unless the caller owns the GT.** `borrowTokenFromGt` reverts with `GtNotOwnedBySender` unless `msg.sender` is `gt.ownerOf(gtId)`. The storage layout and the function's arguments stay the same. This is the check Term Structure shipped in [`TermMaxRouter`](https://github.com/term-structure/termmax-contract/blob/88a88597948ca1aca216986ec73de5e37a57de7b/contracts/v1/router/TermMaxRouter.sol#L344-L346).

```diff
     function borrowTokenFromGt(address recipient, Market market, uint256 gtId, uint256 borrowAmt) external {
-        // FIX: require(gt.ownerOf(gtId) == msg.sender);
+        if (gt.ownerOf(gtId) != msg.sender) revert GtNotOwnedBySender();
         (ERC20 ft, ERC20 xt,,,) = market.tokens(); // STORY3
         uint256 issueFtFeeRatio = market.issueFtFeeRatio();
         uint128 debtAmt = uint128((borrowAmt * DECIMAL_BASE) / (DECIMAL_BASE - issueFtFeeRatio));
         uint256 ftOutAmt = market.issueFtByExistedGt(address(this), debtAmt, gtId);
```

```diff
 }
+
+error GtNotOwnedBySender();
```

**Why it stops the exploit.** The attack calls `borrowTokenFromGt` with the victim's gtId 1 and the attacker as recipient. `gt.ownerOf(1)` is the victim, so the call reverts with `GtNotOwnedBySender` before `issueFtByExistedGt`. The attacker's debt balance stays 0 and gtId 1 records no debt. The same function still pays an owner: calling it on their own id returns 8000000000 debt tokens and records 8000000000 of debt on that GT.

**Provenance.** The published `TermMaxRouter.borrowTokenFromGt` (and the same function on `TermMaxRouterV1Plus` and `TermMaxRouter_Repay_Gt`) reverts `GtNotOwnedBySender()` when `gt.ownerOf(gtId) != msg.sender`. `testBorrowTokenFromGtInvalidSender` expects that selector. The Cantina report records the finding as addressed in PR 4 and PR 5, and the fix review marked it verified. Those routers load the GT from `market.tokens()`; this model stores that same GT on the router, so the check uses the router's `gt`. The published function also has `whenNotPaused` and reads `mintGtFeeRatio` instead of `issueFtFeeRatio`; those edits are separate from this check. The audit recommendation was the same ownership test, written as `require(gt.ownerOf(gtId) == msg.sender)`.

**Verified with Foundry.** The patched copy is [patch/src/test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c.sol](patch/src/test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c.sol). [test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c_patch.sol](test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c_patch.sol) runs the same `Exploit` against it.

```bash
cd 54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_receives_80e8_debt_against_victim_gt` (control, original code) | PASS: attacker debt balance 80e8, victim GT debt 80e8, owner unchanged |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `GtNotOwnedBySender`; attacker debt 0, victim GT debt 0 |
| `test_patched_ownerBorrowStillWorks` (owner borrow) | PASS: owner receives 8000000000 debt tokens and the GT records 8000000000; a non-owner call reverts and that caller receives 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `ownerOf` check that reverts with `GtNotOwnedBySender`.

## How to reproduce

```bash
cd 54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c_exp
forge test -vv
```

`test_exploit_attacker_receives_80e8_debt_against_victim_gt` asserts the attacker debt balance, the victim debt, and the unchanged owner. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_competition_term_structure_february2025.pdf
