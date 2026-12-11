# Gondi — refinanceFromLoanExecutionData missing tokenId check

> **Vulnerability classes:** vuln/wrong-condition · vuln/direct-drain · vuln/access-roles

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.sol](test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — borrower refinances a junk-NFT loan using a blue-chip-only offer by spoofing `executionData.tokenId`; lender funds principal while only the junk NFT remains in escrow |
| **Protocol** | [Gondi](https://www.gondi.xyz) — NFT multi-source lending |
| **Vulnerable code** | `refinanceFromLoanExecutionData` passes `executionData.tokenId` into `_processOffersFromExecutionData` without requiring equality to `loan.nftCollateralTokenId` |
| **Bug class** | Missing collateral-id consistency check on refinance |
| **Finding** | Code4rena — Gondi, 2024-04 · #35206 · reporter **minhquanym** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.md) |
| **Status** | Audit finding — confirmed and mitigated (`tokenIdCheck` added) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Refinance re-uses the NFT already in escrow (no transfer out/in).
2. Offer validation uses attacker-controlled `executionData.tokenId`.
3. No check that it matches the escrowed `loan.nftCollateralTokenId`.
4. Lender accepts a blue-chip id; escrow still holds junk → undercollateralized loan.

## The vulnerable code

```solidity
// FIX would be: require(executionData.tokenId == loan.nftCollateralTokenId);
uint256 newLoanId = _processOffersFromExecutionData(
    loan,
    executionData.principalReceiver,
    executionData.tokenId, // @> VULN: unmatched with loan.nftCollateralTokenId
    newOfferId
);
```

**Fix:** `require(executionData.tokenId == loan.nftCollateralTokenId)`.

## Root cause

Refinance optimizes by not moving the NFT, but still lets the borrower name a different token id for offer validation. Lenders' collateral constraints are checked against the spoofed id, not the asset actually secured by the protocol.

## Attack walkthrough

1. Open loan against junk NFT #999.
2. Post refinance offer requiring blue-chip #1.
3. Call refinance with `executionData.tokenId = 1`.
4. Offer validates; principal paid out; escrow still #999.

## Diagrams

```mermaid
flowchart LR
  A["Escrowed NFT #999 junk"] --> B["refinance executionData.tokenId = #1"]
  B --> C["Offer validators check #1"]
  C --> D["Principal paid to borrower"]
  D --> E["Escrow still #999"]
  E --> F["Lender undercollateralized"]
```

## Impact

Lenders can be forced into loans secured by collateral they never accepted. Principal is at risk of total loss relative to the blue-chip they thought they underwrote.

## Fix

**Require the refinance tokenId to match the NFT already in escrow.** `refinanceFromLoanExecutionData()`
now reverts with `InvalidCollateralIdError` unless `executionData.tokenId` equals
`loan.nftCollateralTokenId`, before any offer is processed. Nothing else changes: same storage,
same interface, and the line numbers stay where they were. This is the check Gondi shipped for
H-04 ([mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/44)).

```diff
     /// @notice Refinance: re-use escrowed NFT, process new offers against
-    ///         executionData.tokenId (BUG: not checked against escrowed id).
+    ///         executionData.tokenId (FIX: must equal the escrowed id).
     function refinanceFromLoanExecutionData(
@@
         require(loan.active, "inactive");
         require(msg.sender == loan.borrower, "borrower");
 
-        // FIX would be: require(executionData.tokenId == loan.nftCollateralTokenId);
+        if (loan.nftCollateralTokenId != executionData.tokenId) revert("InvalidCollateralIdError"); // FIX
 
-        // @> VULN: executionData.tokenId used for offer validation with no check
-        // that it equals loan.nftCollateralTokenId (the NFT still in escrow).
-        // A borrower can pass a blue-chip id that lenders accept while the
-        // escrowed collateral remains a junk NFT.
+        // executionData.tokenId is now known to be the escrowed NFT, so the
+        // offer validation below checks the collateral that actually secures
+        // the new loan; a spoofed blue-chip id reverts above instead of
+        // getting a junk-NFT loan funded.
         uint256 newLoanId = _processOffersFromExecutionData(
             loan,
             executionData.principalReceiver,
-            executionData.tokenId, // @> VULN: unmatched with loan.nftCollateralTokenId
+            executionData.tokenId, // == loan.nftCollateralTokenId (checked above)
             newOfferId
         );
```

**Why it stops the exploit.** The attack refinances the loan on junk NFT #999 into an offer that
only accepts token #1, by passing `executionData.tokenId = 1`. With the fix, that call compares
1 with the escrowed 999 and reverts with `InvalidCollateralIdError` before
`_processOffersFromExecutionData` runs: the blue-chip lender's 100 USDC never moves, no new loan
is recorded, and the revert unwinds the whole `run()`. A refinance that names the escrowed NFT
goes through as before, and every offer is now checked against the collateral that really
secures the new loan.

**Provenance.** Gondi added this check right after the principal/collection address check in
`refinanceFromLoanExecutionData` (florida-contracts PR 396, commit `37ea51b`, branch `fix/54`).
The 2024-05 mitigation review confirmed it
([oakcobalt](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/44),
[minhquanym](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/53),
[bin2chen](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/5)); the fix
repository itself is private, so the shipped diff is taken from those reviews. The real contract
uses the custom error `InvalidCollateralIdError()`; the reduced contract here uses string
reverts, so it reverts with the same name as a reason string, as its `_checkValidators` already does.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.sol](patch/src/test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.sol);
[test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check_patch.sol](test/35206-h-04-function-refinancefromloanexecutiondata-does-not-check_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_refinance_spoofed_tokenId_undercollateralizes_lender` (control, original code) | PASS: refinance into the token-#1-only offer succeeds; new loan 2 is active for 100 USDC with junk #999 as its only collateral |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidCollateralIdError`; no loan exists, the 200 USDC lender capital is untouched |
| `test_patched_spoofedRefinanceLeavesBlueChipLenderUntouched` | PASS: after a real loan on #999, the spoofed refinance reverts; the blue-chip lender keeps its 100 USDC, its offer stays open, loan 1 is unchanged |
| `test_patched_honestRefinanceStillWorks` (functionality) | PASS: a 150 USDC offer for #999 refinances the loan; old lender repaid 100, borrower nets 150, new loan secured by #999 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new tokenId check, where the
refinance reverts.

## Taxonomy

- genome: wrong-condition, direct-drain, access-roles, liquidation-underwater, oracle-freshness, reward-accounting
- sector: lending, nft, nft-lending, staking
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #35206](https://github.com/Auditware/AuditVault/blob/main/findings/35206-h-04-function-refinancefromloanexecutiondata-does-not-check.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi](https://github.com/code-423n4/2024-04-gondi) `refinanceFromLoanExecutionData` / `_processOffersFromExecutionData` / `_checkValidators`
