# Tapioca DAO — repay allowance checked on part, pulls elastic

> **Vulnerability classes:** vuln/wrong-condition · vuln/direct-drain · vuln/vote-delegation-loop

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.sol](test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — spender approved for `part` can pull more asset than allowed once interest makes elastic > base |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `BigBang._repay` / `SGLBorrow.repay` — `allowedBorrow(from, part)` then withdraw `amount` |
| **Bug class** | Unit mismatch (part vs elastic) in allowance |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27534 · reporter **zzzitron** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.md) |
| **Status** | Audit finding with Hardhat PoC in report |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `approveBorrow` documents a maximum spendable amount.
2. `repay` checks allowance against debt `part`.
3. `_repay` converts part→elastic and withdraws `amount > part` after interest.

## The vulnerable code

```solidity
function repay(..., uint256 part) public allowedBorrow(from, part) {
    return _repay(from, to, part);
}
function _repay(...) internal returns (uint256 amount) {
    (totalBorrow, amount) = totalBorrow.sub(part, true);
    // @> VULN: pulls elastic amount, not part
    yieldBox.withdraw(assetId, from, address(this), amount, 0);
}
```

**Fix:** check allowance against the elastic `amount` actually pulled.

## Root cause

Allowance units are treated as asset amounts, but the check uses debt-share parts while the pull uses elastic.

## Attack walkthrough

1. Victim approves spender for 1e18 part; victim funds YieldBox.
2. Market elastic > base after accrual.
3. Spender repays 1e18 part → pulls >1e18 asset from victim.

## Diagrams

```mermaid
flowchart LR
  A["allowance = 1e18 part"] --> B["repay part=1e18"]
  B --> C["amount = part * elastic / base"]
  C --> D["amount > 1e18 when elastic > base"]
  D --> E["yieldBox.withdraw amount from granter"]
```

## Impact

Approved repayers can overspend the granter's YieldBox asset balance beyond the stated allowance; gap grows with interest.

## Taxonomy

- genome: wrong-condition, direct-drain, vote-delegation-loop
- sector: governance, lending, staking, token
- severity: high
- platform: code4rena

## Fix

**Check repay allowance against the elastic amount pulled.** `_repay` previews the elastic asset `amount` with `sub(part, true)`, requires a spender's `allowanceBorrow` to cover that `amount`, and withdraws the same `amount`. The debtor still repays with no allowance, and an unlimited approval is still not decremented. Storage layout and the `repay` signature are unchanged.

```diff
-    modifier allowedBorrow(address from, uint256 part) {
-        if (from != msg.sender) {
-            uint256 a = allowanceBorrow[from][msg.sender];
-            require(a >= part, "borrow allow");
-            if (a != type(uint256).max) allowanceBorrow[from][msg.sender] = a - part;
-        }
-        _;
-    }
-
-    /// @dev Public repay — checks allowance on `part` only.
+    /// @dev Public repay. A spender's allowance is checked inside `_repay`
+    /// against the elastic asset amount, not the debt part.
     function repay(address from, address to, bool /*skim*/, uint256 part)
         external
-        allowedBorrow(from, part)
         returns (uint256 amount)
     {
         return _repay(from, to, part);
     }

-    /// @dev Verbatim reduction: pulls elastic `amount`, not `part`.
+    /// @dev Pulls elastic `amount`. A spender's allowance must cover that amount.
     function _repay(address from, address to, uint256 part) internal returns (uint256 amount) {
-        (totalBorrow, amount) = totalBorrow.sub(part, true);
+        Rebase memory next = totalBorrow;
+        (, amount) = next.sub(part, true);

+        // Allowance is the maximum asset the spender may pull. Spend `amount`,
+        // the same elastic value passed to yieldBox.withdraw.
+        if (from != msg.sender) {
+            uint256 a = allowanceBorrow[from][msg.sender];
+            require(a >= amount, "borrow allow");
+            if (a != type(uint256).max) allowanceBorrow[from][msg.sender] = a - amount;
+        }
+
+        totalBorrow = next;
         userBorrowPart[to] -= part;

-        // @> VULN: allowance was checked on `part`, but `amount` (elastic) is
-        // withdrawn from `from`. When elastic > base (interest), amount > part.
-        // FIX: check allowance against `amount` (or convert allowance units).
         yieldBox.withdraw(assetId, from, address(this), amount, 0);
     }
```

**Why it stops the exploit.** The spender is approved for `1e18` and calls `repay` for that `part` while `totalBorrow.elastic` is `10000136987569097987` and `base` is `10e18`. `sub(part, true)` values the part at `1000013698756909799` of asset, `13698756909799` above the allowance. `require(a >= amount, "borrow allow")` reverts before `yieldBox.withdraw`. The victim's YieldBox balance stays `5e18`, the allowance stays `1e18`, and the debt stays `10e18`.

**Provenance.** This is the mitigation from Code4rena 2023-07-tapioca H-44 ([issue 918](https://github.com/code-423n4/2023-07-tapioca-findings/issues/918)), confirmed by 0xRektora: calculate the asset amount actually pulled and check the allowance against that amount instead of the debt part. The issue thread has no fix commit. The later `BBLendingCommon._repay` in the February 2024 contest ([BBLendingCommon.sol](https://github.com/sherlock-audit/2024-02-tapioca/blob/main/Tapioca-bar/contracts/markets/bigBang/BBLendingCommon.sol)) previews the elastic amount and then converts it to a collateral share with `_computeAllowanceAmountInAsset`. That share conversion is the separate allowance-unit issue, and this reduction's `allowanceBorrow` is already the maximum asset the spender may draw. That later preview used `sub(part, false)` while the withdrawal used `sub(part, true)`, which [Sherlock issue 150](https://github.com/sherlock-audit/2024-02-tapioca-judging/issues/150) flagged because the allowance could be short of the rounded-up pull. This patch spends `allowanceBorrow` by the same rounded-up elastic amount `yieldBox.withdraw` pulls.

**Verified with Foundry.** The patched copy is [patch/src/test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.sol](patch/src/test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.sol). [test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow_patch.sol](test/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test.

```bash
cd 27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_repay_pulls_more_than_allowed_part` (control, original code) | PASS: `run()` pulls more than the `1e18` allowance |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `borrow allow`; YieldBox balance stays `5e18`, allowance stays `1e18`, debt stays `10e18` |
| `test_patched_elasticAllowanceRepays` (functionality) | PASS: an allowance of `1000013698756909799` pulls that amount, spends the allowance, and reduces debt by `1e18` part |
| `test_patched_maxAllowanceStaysUnlimited` (functionality) | PASS: `type(uint256).max` pulls `1000013698756909799` and is not decremented |
| `test_patched_selfRepayNeedsNoAllowance` (functionality) | PASS: the debtor repays that same elastic amount with allowance 0 |
| `test_patched_parAllowancePullsPart` (functionality) | PASS: when elastic equals base, an allowance of `1e18` pulls exactly `1e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed market. "Go to the fix" stops on `require(a >= amount, "borrow allow")`, where the `1e18` allowance is below the elastic pull.

## Sources

- [AuditVault finding #27534](https://github.com/Auditware/AuditVault/blob/main/findings/27534-h-44-bigbangrepay-and-singularityrepay-spend-more-than-allow.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from BigBang._repay / MarketERC20 approveBorrow semantics @ tapioca-bar-audit
