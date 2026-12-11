# Regnum Aurum: DebtToken total supply counts interest twice

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/incorrect-order-of-operations`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 40 borrow under a 300 cap is rejected while true debt is 250 |
| **Vulnerable contract** | `DebtToken.mint` and `DebtToken.totalSupply` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Interest already scaled by the index is minted into the scaled supply and then scaled again |

## TL;DR

`totalSupply` returns `scaledSupply.rayMul(index)`. `mint` adds `scaledBalanceIncrease`, which is already `rawDebt.rayMul(newIndex) - rawDebt.rayMul(oldIndex)`, on top of the new scaled principal. After a 100 borrow, an index doubling, and a 50 borrow, scaled supply is 225 and the view is 450. True debt is 250. A cap of 300 rejects the next 40 borrow. Minting only the scaled principal leaves the view at 250, and that borrow succeeds.

## The vulnerable code

```solidity
function totalSupply() public view returns (uint256) {
    return rayMul(scaledSupply, pool.getNormalizedDebt());
}

if (storedIndex != 0 && storedIndex < poolUsageIndex) {
    scaledBalanceIncrease = rayMul(rawDebtBalance, poolUsageIndex) - rayMul(rawDebtBalance, storedIndex);
}
uint256 amountToMint = amountScaled + scaledBalanceIncrease; // @> VULN: interest already scaled by the index is added to the scaled supply, and totalSupply rayMuls it again
```

`rawDebtBalance` is the scaled balance. The increase is a token-unit interest amount, not a new scaled principal. The fix mints `amountScaled` only and lets `totalSupply` apply the index once.

## Preconditions

- The usage index starts at 1 ray. Alice borrows 100. Scaled principal minted is 100.
- The index doubles. True debt on that principal is 200.
- Alice borrows 50 more. The cap is 300. Bob then tries to borrow 40.

## Attack walkthrough

1. First mint: increase is 0, scaled supply is 100, view supply is 100.
2. Index doubles. The pool's true-debt tracker becomes 200.
3. Second mint: new scaled principal is 25. The rayMul increase is 100. `amountToMint` is 125. Scaled supply is 225.
4. View supply is `225 rayMul 2 ray` = 450. True debt is 250.
5. Bob's 40 borrow sees `450 + 40 > 300` and is rejected. `250 + 40` is 290 and is under the cap.
6. The control token mints only scaled principal. After the same sequence the view is 250 and Bob's borrow is accepted. True debt becomes 290.

## Diagrams

```mermaid
flowchart TD
    A["Alice borrows 100 at index 1"] --> B["Index doubles and true debt is 200"]
    B --> C["Alice borrows 50"]
    C --> D["VULN: mint adds 100 of already-indexed interest to scaled supply"]
    D --> E["View supply is 450 and true debt is 250"]
    E --> F["Cap of 300 rejects Bob's 40 borrow"]
    C --> G["Control mints only the 25 of new scaled principal"]
    G --> H["View supply is 250 and Bob's borrow is accepted"]
```

## Impact

Borrowers who already have debt inflate `DebtToken.totalSupply` the next time interest is minted into the scaled balance. The lending pool's 300 borrow cap then refuses a 40 borrow that the 250 of true debt would still allow. Every other reader of `totalSupply`, including `reserve.totalUsage`, sees the same 450 instead of 250.

## Fix

**Track borrowed principal separately and scale only that in totalSupply.** `mint` adds the new
scaled principal (`amountScaled`) to a new `scaledPrincipalSupply`, and `totalSupply` multiplies
only that by the usage index. The borrower's own balance still receives the interest exactly as
before. The new variable is declared last, so it takes a new slot after the existing ones; the
interface and the other functions are unchanged.

```diff
     function totalSupply() public view returns (uint256) {
-        return rayMul(scaledSupply, pool.getNormalizedDebt());
+        return rayMul(scaledPrincipalSupply, pool.getNormalizedDebt()); // FIX: only borrowed principal is scaled by the index
     }
 
     function mint(address onBehalfOf, uint256 amount, uint256 poolUsageIndex) external {
         require(msg.sender == address(pool), "pool");
         uint256 amountScaled = rayDiv(amount, poolUsageIndex);
         uint256 rawDebtBalance = scaledBalance[onBehalfOf];
         uint256 storedIndex = positionIndex[onBehalfOf];
         uint256 scaledBalanceIncrease;
         if (storedIndex != 0 && storedIndex < poolUsageIndex) {
             scaledBalanceIncrease = rayMul(rawDebtBalance, poolUsageIndex) - rayMul(rawDebtBalance, storedIndex);
         }
-        uint256 amountToMint = amountScaled + scaledBalanceIncrease; // @> VULN: interest already scaled by the index is added to the scaled supply, and totalSupply rayMuls it again
+        uint256 amountToMint = amountScaled + scaledBalanceIncrease; // interest still goes to the borrower's own balance
         scaledBalance[onBehalfOf] += amountToMint;
         scaledSupply += amountToMint;
+        scaledPrincipalSupply += amountScaled; // FIX: track the borrowed amounts (scaled) separately from the minted interest
         positionIndex[onBehalfOf] = poolUsageIndex;
     }
+
+    uint256 public scaledPrincipalSupply; // FIX: new state, appended after the existing slots
 }
```

**Why it stops the exploit.** The inflation came from the second mint adding 100 of
already-indexed interest to the supply that `totalSupply` scales. With the fix that mint adds only
the 25 of new scaled principal to `scaledPrincipalSupply` (125 in total), and `totalSupply` reads
125 times the doubled index: 250, the true debt, instead of 450. Bob's 40 borrow is accepted
(250 + 40 = 290, under the 300 cap). The run's own check that it read the inflated 450
(`require(inflated == 450e18, "supply")`) reverts with `supply`, so the whole run is rolled back.

**Provenance.** Pashov's recommendation for H-03: track separately the amount of `DebtToken` minted
for borrowed amounts and normalize that amount by the usage index in `totalSupply`. The patch
implements exactly that. No protocol fix could be checked: the review is no longer at the linked
path in pashov/audits, and the Regnum Aurum contracts repository is private. The PoC's
`DebtTokenFixed` control instead stops minting the interest at all; the patch keeps the per-user
interest credit and changes only what the supply view counts.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol](patch/src/test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol);
[test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_patch.sol](test/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_supply_inflation_blocks_the_next_borrow` (control, original code) | PASS: view supply 450, true debt 250, Bob's 40 borrow rejected |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `supply`; replaying the same borrows, the view supply is 250, Bob's 40 borrow is accepted and supply and true debt are both 290 |
| `test_patched_supplyTracksTrueDebtAndCapStillHolds` (functionality) | PASS: two borrowers at indexes 1 and 2, two accruals: supply equals true debt (90, 180, 300); the 300 cap still rejects a 1 borrow; Alice's own balance still includes her interest (65 scaled) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `DebtToken`. "Go to the fix" stops on `totalSupply` returning 250 after
the second borrow.

## How to reproduce

```bash
cd 66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_exp
forge test -vv
```

`test_exploit_supply_inflation_blocks_the_next_borrow` asserts view supply 450, true debt 250, and Bob blocked. `test_control_scaled_principal_stays_under_the_cap` asserts view supply 250 and Bob's borrow succeeding.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66165-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
