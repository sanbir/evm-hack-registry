# Gondi — distribute() lacks access control (Pool accounting corruption)

> **Vulnerability classes:** vuln/access-roles · vuln/direct-drain · vuln/liquidation-logic

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.sol](test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone calls `LiquidationDistributor.distribute` with a junk ERC20 as `principalAddress` and the Pool as lender; Pool credits junk as real assets; dust depositor drains victim USDC |
| **Protocol** | [Gondi](https://www.gondi.xyz) — NFT lending |
| **Vulnerable code** | `LiquidationDistributor.distribute` — no access control; `Pool.loanLiquidation` treats `_received` as asset inflow without a token check |
| **Bug class** | Missing access control → accounting inflation → fund theft |
| **Finding** | Code4rena — Gondi, 2024-04 · #35205 · reporter **zhaojie** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.md) |
| **Status** | Audit finding — confirmed and mitigated (caller check added) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `distribute()` is permissionless.
2. Attacker crafts a loan: `principalAddress = Junk`, sole lender = Pool.
3. Junk is transferred to the Pool; `loanLiquidation` does `totalAssets += _received`.
4. Attacker with a dust USDC deposit withdraws ~2× real USDC, draining victims.

## The vulnerable code

```solidity
/// @> VULN: no access control
function distribute(address originator, Loan memory loan, uint256 amount) external {
    MockERC20 token = MockERC20(loan.principalAddress);
    token.transferFrom(msg.sender, address(this), amount);
    ...
    Pool(lender).loanLiquidation(..., _sent, ...);
}
```

**Fix:** only allow Loan contracts to call `distribute`.

## Root cause

`distribute` trusts caller-supplied loan struct fields. The Pool's `loanLiquidation` never receives `principalAddress`, so it cannot reject junk tokens — any amount reported as `_received` inflates share pricing.

## Attack walkthrough

1. Victim deposits 1000 USDC; attacker deposits 1 USDC dust.
2. Attacker calls `distribute` with 1000 Junk → Pool as lender.
3. `totalAssets` becomes 2001 while real USDC is still 1001.
4. Attacker withdraws 1 share → ~1.999 USDC stolen excess.

## Diagrams

```mermaid
sequenceDiagram
  participant Attacker
  participant Dist as LiquidationDistributor
  participant Pool
  Attacker->>Dist: distribute fake loan principal=Junk
  Dist->>Pool: transfer Junk + loanLiquidation received
  Note over Pool: totalAssets inflated
  Attacker->>Pool: withdraw dust shares
  Pool-->>Attacker: excess real USDC
```

## Impact

Direct theft of depositor USDC/WETH via share-price inflation. Permissionless surface means any address can spam and corrupt accounting.

## Fix

**Only let the owner-set liquidator call distribute().** `distribute()` now reverts with
`InvalidCallerError` unless `msg.sender` is `getLiquidator`, an address that only the owner can
set through `setLiquidator` (which rejects `address(0)`). This is the fix Gondi shipped for H-03
(florida-contracts PR #364, quoted in the
[mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/43)).
The new state (`owner`, `getLiquidator`) is appended to the distributor; `distribute()`,
`Pool` and everything else keep their interface and code.

```diff
 contract LiquidationDistributor {
     LoanManagerRegistry public immutable registry;
+    address public owner;
+    address public getLiquidator; // FIX: the only contract allowed to call distribute()
 
+    error InvalidCallerError();
+    error LiquidatorCannotBeUpdatedError();
+    event LiquidatorSet(address liquidator);
+
...
     constructor(LoanManagerRegistry _registry) {
         registry = _registry;
+        owner = msg.sender;
     }
 
-    /// @notice @> VULN: no access control — anyone can call with a crafted loan.
-    ///         FIX: only allow Loan contracts to call distribute().
+    function setLiquidator(address _liquidator) external {
+        require(msg.sender == owner, "UNAUTHORIZED");
+        if (_liquidator == address(0)) {
+            revert LiquidatorCannotBeUpdatedError();
+        }
+        getLiquidator = _liquidator;
+
+        emit LiquidatorSet(_liquidator);
+    }
+
+    /// @notice FIX: only the owner-set liquidator can call distribute().
     function distribute(address originator, Loan memory loan, uint256 amount) external {
+        if (msg.sender != getLiquidator) {
+            revert InvalidCallerError();
+        }
         // Pull "settlement" funds (attacker-chosen token) from the caller.
         MockERC20 token = MockERC20(loan.principalAddress);
         token.transferFrom(msg.sender, address(this), amount);
```

**Why it stops the exploit.** The attack needs to call `distribute()` itself with a fake loan
(`principalAddress` = Junk, lender = Pool), so that the Pool's `loanLiquidation` books 1000 Junk
as 1000 USDC. With the fix that call reverts with `InvalidCallerError` before any token moves:
no Junk reaches the Pool, `totalAssets` stays at 1001 USDC, and the attacker's 1 share still
redeems for exactly 1 USDC. On the original code the same attack withdrew 1.999 USDC
(1999000999000999000 wei) for that share, taken from the victim's 1000.

**Provenance.** The Code4rena recommendation was to let only Loan contracts call
`distribute()`. Gondi instead restricted it to the liquidator, `getLiquidator`, set by the owner
(`setLiquidator`, `onlyOwner`); the three mitigation reviewers
([oakcobalt](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/43),
[minhquanym](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/52),
[bin2chen](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/4)) quote the
code and confirmed the mitigation. The patch applies it to the reduced contract. Gondi uses
solmate's `Owned`; the patch stands in for it with an `owner` set to the deployer and the same
`UNAUTHORIZED` reason. In this self-contained PoC the `Exploit` constructor also plays the
deployer (it creates the Pool, the registry and the distributor); it never registers a
liquidator, and the attack in `run()` calls `distribute()` directly, which is what the check
rejects.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.sol](patch/src/test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.sol);
[test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon_patch.sol](test/35205-h-03-function-distribute-lacks-access-control-allowing-anyon_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_permissionless_distribute_drains_pool_usdc` (control, original code) | PASS: 1 USDC of shares withdraws 1.999 USDC; the pool is left with less than the victim's 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidCallerError`; `totalAssets` and pool USDC stay 1001, no Junk in the pool, the dust share redeems at par and the victim's 1000 USDC remain |
| `test_patched_liquidatorCanDistribute` (functionality) | PASS: the owner-set liquidator distributes 500 USDC of proceeds to the Pool; the depositor redeems 1500 USDC |
| `test_patched_onlyOwnerSetsLiquidator` (functionality) | PASS: a stranger's `setLiquidator` reverts with `UNAUTHORIZED`; `address(0)` reverts with `LiquidatorCannotBeUpdatedError` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed distributor. "Go to the fix" stops on the caller check that reverts
the attacker's `distribute()` call.

## Taxonomy

- genome: liquidation-logic, variant, direct-drain, access-roles, liquidation-underwater, timestamp-dependence
- sector: lending, stable, staking-pool, token
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #35205](https://github.com/Auditware/AuditVault/blob/main/findings/35205-h-03-function-distribute-lacks-access-control-allowing-anyon.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi](https://github.com/code-423n4/2024-04-gondi) `LiquidationDistributor.distribute` + Pool `loanLiquidation`
