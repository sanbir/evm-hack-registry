# Any attempt to liquidate a user will fail — StabilityPool never holds crvUSD

> **Vulnerability classes:** liquidation-logic · reward-accounting · permanent

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/57187-…_exp.sol](test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/codehawks` · `severity/high` · genome: `liquidation-logic` · `liquidation-underwater` · `permanent`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — every `liquidateBorrower` reverts `InsufficientBalance`; undercollateralized debt cannot be closed |
| **Protocol** | Core contracts (Codehawks) — `StabilityPool.liquidateBorrower` |
| **Vulnerable code** | Requires `crvUSDToken.balanceOf(this) >= scaledUserDebt` but SP never receives crvUSD |
| **Bug class** | Liquidity source mismatch / broken liquidation path |
| **Finding** | Codehawks · #57187 · reporter **s4muraii77** |
| **Report** | N/A (AuditVault capture) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.md) |
| **Fix** | Hold crvUSD in SP, or pull from `reserveRTokenAddress` before repaying debt |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Operational deposits route crvUSD into the reserve, never into the StabilityPool.
2. A borrower has outstanding debt and should be liquidatable.
3. `liquidateBorrower` reads SP's crvUSD balance (always 0) and reverts `InsufficientBalance`.
4. Debt remains; solvency invariant is broken.

## Vulnerable code

```solidity
function liquidateBorrower(address userAddress) external onlyManagerOrOwner nonReentrant whenNotPaused {
    _update();
    uint256 userDebt = lendingPool.getUserDebt(userAddress);
    uint256 scaledUserDebt = WadRayMath.rayMul(userDebt, lendingPool.getNormalizedDebt());
    if (userDebt == 0) revert InvalidAmount();
    uint256 crvUSDBalance = crvUSDToken.balanceOf(address(this)); // @> VULN
    if (crvUSDBalance < scaledUserDebt) revert InsufficientBalance(); // @> VULN
    // ...
}
```

## Diagrams

```mermaid
flowchart LR
  Deposit["LendingPool.deposit"] --> Reserve["reserveRTokenAddress"]
  Repay["LendingPool.repay"] --> Reserve
  SP["StabilityPool"] -->|"balanceOf = 0"| Check{"balance >= debt?"}
  Check -->|no| Revert["revert InsufficientBalance"]
  Check -->|never yes in lifecycle| OK["finalizeLiquidation"]
```

## Impact

Liquidations are permanently bricked under normal operation → bad debt accumulates and protocol solvency breaks.

## Fix

**Pull the liquidation shortfall from the reserve instead of requiring the StabilityPool to hold
crvUSD.** `liquidateBorrower` uses the pool's own crvUSD first and pulls only the shortfall from
`reserveRTokenAddress`, where `LendingPool.deposit` sends crvUSD. It reverts `InsufficientBalance`
only when the reserve cannot cover that shortfall. To make the pull possible, the model's `Reserve`
gets an RToken-style `transferAsset` that only its registered pool can call. `StabilityPool.initialize`
registers the pool once, in the deployment transaction. `LendingPool`, the `Exploit` and the
existing state variables are unchanged.

```diff
         require(msg.sender == owner, "only owner");
         crvUSDToken = MockCrvUSD(crvUSD_);
         lendingPool = LendingPool(lendingPool_);
+        Reserve(lendingPool.reserveRTokenAddress()).setReservePool(); // FIX: SP is the pool that may draw on the reserve
     }
 
         if (userDebt == 0) revert InvalidAmount();
-        uint256 crvUSDBalance = crvUSDToken.balanceOf(address(this)); // @> VULN: SP never holds crvUSD
-        if (crvUSDBalance < scaledUserDebt) revert InsufficientBalance(); // @> VULN: always reverts in lifecycle
-        // FIX: pull scaledUserDebt from reserveRTokenAddress (or keep crvUSD here)
+        uint256 crvUSDBalance = crvUSDToken.balanceOf(address(this));
+        // FIX: own crvUSD first; the shortfall is pulled from reserveRTokenAddress, where deposits actually sit
+        uint256 shortfall = crvUSDBalance >= scaledUserDebt ? 0 : scaledUserDebt - crvUSDBalance;
+        address reserve = lendingPool.reserveRTokenAddress();
+        if (crvUSDToken.balanceOf(reserve) < shortfall) revert InsufficientBalance();
+        if (shortfall > 0) Reserve(reserve).transferAsset(crvUSDToken, address(this), shortfall);
         bool approveSuccess = crvUSDToken.approve(address(lendingPool), scaledUserDebt);
 
 contract Reserve {
-    // empty holder of crvUSD routed by LendingPool.deposit
+    // holder of crvUSD routed by LendingPool.deposit
+    address public reservePool; // FIX: the one pool allowed to move the reserve's crvUSD
+
+    /// @dev FIX: set once, by StabilityPool.initialize in the deployment transaction.
+    function setReservePool() external {
+        require(reservePool == address(0), "reserve pool already set");
+        reservePool = msg.sender;
+    }
+
+    /// @dev FIX: like RToken.transferAsset, only the reserve pool can move the underlying out.
+    function transferAsset(MockCrvUSD token, address to, uint256 amount) external {
+        require(msg.sender == reservePool, "only reserve pool");
+        token.transfer(to, amount);
+    }
 }
```

**Why it stops the exploit.** Without the fix, the run deposits 10_000 crvUSD (it lands in the
reserve) and records a borrower with 1000e18 debt. `liquidateBorrower` then compares the pool's own
balance, 0, to the debt and reverts. With the fix the shortfall is 1000e18 and the reserve holds
10_000e18. `transferAsset` moves 1000e18 to the pool, the pool approves it to the lending pool, and
`finalizeLiquidation` closes the debt. The run's check that the liquidation failed
(`require(liquidationReverted, …)`) now reverts with `harm not demonstrated: liquidation should fail`.
Replaying the same lifecycle after that revert liquidates the borrower: the debt goes to 0, the
borrower is marked liquidated, and the reserve drops from 10_000e18 to 9000e18.

**Provenance.** This follows the finding's recommended mitigation: let `StabilityPool` pull the funds
from `reserveRTokenAddress`. No fix commit for this finding is published. RAAC's later code
([GuardianOrg/RAAC-Core-Contracts-Bounty-Contest, `LiquidationStrategyProxy.liquidateBorrower`](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/97587ed3688ff62ab67e292719bbd4a33140b264/contracts/core/pools/StabilityPool/LiquidationStrategyProxy.sol#L69-L79))
also covers the debt with the pool's crvUSD first. It sources the shortfall differently: it checks
that the pool holds enough rTokens and calls `lendingPool.withdraw(shortfall)`, which redeems the
pool's own rTokens for crvUSD out of the reserve. This reduced model has no rTokens or stability
deposits, so the patch pulls the shortfall straight from the reserve, as the recommendation says.
Pulling only the shortfall, and checking that the reserve can cover it before moving anything,
come from RAAC's later code. In the model, `finalizeLiquidation` still only zeroes the debt and
does not collect the approved crvUSD. That part is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.sol](patch/src/test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.sol).
[test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp_patch.sol](test/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the pool holds 0 crvUSD, the liquidation reverts, and the borrower keeps 1000e18 debt |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm not demonstrated: liquidation should fail`. On the same state, the liquidation closes the 1000e18 debt and the reserve drops to 9000e18 |
| `test_patched_liquidationPullsOnlyShortfall` (functionality) | PASS: the liquidation reverts `InsufficientBalance` while the reserve (500e18) cannot cover the 600e18 shortfall. With the pool's own 400e18 it later pulls exactly 600e18, and it takes nothing when the pool already holds enough. Only the registered pool can call `transferAsset`, and only the owner can liquidate |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed StabilityPool. "Go to the fix" stops on the line that pulls the 1000
crvUSD shortfall from the reserve.

## Sources

- [AuditVault #57187](https://github.com/Auditware/AuditVault/blob/main/findings/57187-any-attempt-to-liquidate-a-user-will-fail-because-stabilityp.md)
- Reduced `StabilityPool.liquidateBorrower` from the finding (Codehawks / core contracts)
