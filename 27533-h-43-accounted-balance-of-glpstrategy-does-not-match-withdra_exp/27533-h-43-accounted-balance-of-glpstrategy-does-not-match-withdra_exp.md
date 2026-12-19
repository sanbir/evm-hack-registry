# Tapioca DAO — GlpStrategy currentBalance ignores unclaimed rewards

> **Vulnerability classes:** vuln/rounding-direction · vuln/reward-theft · vuln/reward-accounting

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.sol](test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — deposit while rewards pending mints inflated shares; harvest then withdraw steals pro-rata rewards |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `GlpStrategy._currentBalance` — free GLP only |
| **Bug class** | Incomplete NAV / reward accounting |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27533 · reporter **cergyk** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.md) |
| **Status** | Confirmed by Tapioca |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. YieldBox prices shares from `strategy.currentBalance()`.
2. `_currentBalance` omits unclaimed rewards.
3. Deposit → harvest → withdraw extracts older depositors' rewards.

## The vulnerable code

```solidity
function _currentBalance() internal view returns (uint256 amount) {
    // @> VULN: ignores pending rewards
    amount = IERC20(contractAddress).balanceOf(address(this));
}
```

**Fix:** include claimable reward value in `currentBalance`.

## Root cause

Share mint uses incomplete TVL, so late depositors buy cheap shares against pending yield.

## Attack walkthrough

1. Victim deposits 1000 GLP (all free balance).
2. 1000 GLP-equivalent rewards accrue off-balance.
3. Attacker deposits 1000 → gets 1000 shares (1:1 vs free only).
4. Harvest; attacker withdraws → +500 profit (half of pending).

## Diagrams

```mermaid
sequenceDiagram
  participant Victim
  participant YB as YieldBox
  participant Strat as GlpStrategy
  participant Attacker
  Victim->>YB: deposit 1000
  Note over Strat: pending rewards 1000 not in currentBalance
  Attacker->>YB: deposit 1000 gets equal shares
  Attacker->>Strat: harvest
  Attacker->>YB: withdraw all shares
  Note over Attacker: +500 from victim rewards
```

## Impact

Theft of unclaimed strategy rewards from prior depositors.

## Taxonomy

- genome: rounding-direction, reward-theft, variant, integer-bounds, reward-accounting
- sector: governance
- severity: high
- platform: code4rena

## Fix

**Count unclaimed rewards in currentBalance.** `_currentBalance` returns free GLP plus `pendingRewards`. That is the only change in the strategy: the storage layout and the external interface stay as they are. `harvest` still sets `pendingRewards` to 0 in the same step that mints those tokens, so the sum is not counted twice. The patched `Exploit` constructor also creates one unused token so `GlpStrategy` is CREATE nonce 3, the address this page already binds to that contract.

```diff
     function _currentBalance() internal view returns (uint256 amount) {
-        // @> VULN: only free GLP — ignores unclaimed rewards (pendingRewards).
-        // FIX: include claimable reward value in the returned balance.
-        amount = glp.balanceOf(address(this));
+        // Free GLP plus unclaimed rewards, so deposits price the full balance.
+        // pendingRewards is GLP-denominated and harvest clears it when it mints.
+        amount = glp.balanceOf(address(this)) + pendingRewards;
     }
```

```diff
     constructor() {
-        glp = new MockERC20();
+        glp = new MockERC20(); new MockERC20(); // nonce spacer: GlpStrategy is CREATE nonce 3
         strategy = new GlpStrategy(glp);
```

**Why it stops the exploit.** `run()` accrues 1000 ether of rewards and then requires `currentBalance() == 1000 ether`. The patched read is 1000 ether of free GLP plus 1000 ether of `pendingRewards`, so the call reverts with `pending ignored` before the attacker deposits. Profit stays 0. The strategy still holds the victim's 1000 ether GLP, and the victim still has 1000 ether shares. An honest deposit of 1000 ether against 1000 ether of shares and 1000 ether of pending rewards mints 500 ether of shares. After harvest that depositor withdraws 1000 ether, and the first depositor withdraws 2000 ether.

**Provenance.** This is the mitigation in Code4rena H-43 ([issue 932](https://github.com/code-423n4/2023-07-tapioca-findings/issues/932)): include the amount and value of unclaimed rewards in `_currentBalance`. Tapioca confirmed the finding. The thread and the duplicate [issue 785](https://github.com/code-423n4/2023-07-tapioca-findings/issues/785) link no fix commit, and the audited `GlpStrategy` at `05ba7108` still returns only the token balance. This reduction already stores that GLP value in `pendingRewards`, so the patch adds the term. The extra `MockERC20` is not part of the accounting. The original constructor deploys the strategy at CREATE nonce 2, and nonce 3 is `YieldBox`, but the page's source view for `GlpStrategy` is attached to nonce 3. One unused token creation moves the patched strategy onto that address. `glp` stays `immutable`.

**Verified with Foundry.** The patched copy is [patch/src/test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.sol](patch/src/test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.sol). [test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra_patch.sol](test/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test.

```bash
cd 27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_steal_unclaimed_rewards` (control, original code) | PASS: attacker profit is 500 ether, half of the 1000 ether pending rewards |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `pending ignored`; profit 0; victim keeps 1000 ether shares; strategy still holds 1000 ether GLP |
| `test_patched_depositPricesPendingRewards` (functionality) | PASS: a 1000 ether deposit while 1000 ether of rewards are pending mints 500 ether shares, withdraws 1000 ether, and the first depositor withdraws 2000 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed strategy. "Go to the fix" stops on the return that adds `pendingRewards` to the free GLP.

## Sources

- [AuditVault finding #27533](https://github.com/Auditware/AuditVault/blob/main/findings/27533-h-43-accounted-balance-of-glpstrategy-does-not-match-withdra.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from GlpStrategy._currentBalance + YieldBox depositAsset share mint
