# Regnum Aurum: DebtToken total supply double-counts interest and blocks a borrow that still fits the cap

> **Vulnerability classes:** `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 400-token borrow that fits the 2500 cap is refused. Reported debt is 4100; real debt is 2100 |
| **Vulnerable contract** | `DebtToken.mint` / `DebtToken.totalSupply` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Scaled interest is minted, then multiplied by the usage index again |

## TL;DR

`mint` adds `scaledBalanceIncrease` — interest that is already the raw balance times the usage index — into the scaled token supply. `totalSupply()` then `rayMul`s that whole supply by the index. After a 1000 principal borrow, an index move from 1 to 2, and a further 100 borrow, the view supply is 4100 while borrowers truly owe 2100. The 2500 borrow cap rejects another 400 even though 2100 + 400 is exactly the cap.

## The vulnerable code

```solidity
scaledBalanceIncrease = rawDebtBalance.rayMul(poolUsageIndex) - rawDebtBalance.rayMul(positionIndex); // @> VULN
uint256 amountToMint = amountScaled + scaledBalanceIncrease; // @> VULN
return super.totalSupply().rayMul(ILendingPool(_lendingPool).getNormalizedDebt());
```

The report's fix is to track borrowed principal separately and scale only that amount in `totalSupply()`. The control mint writes `amountScaled` alone. Reported supply then equals real debt (2100) and the 400 borrow is allowed.

## Root cause

Interest belongs in the index. Putting it into the scaled balance and multiplying by the index again counts it twice. Every consumer of `totalSupply()`, including the borrow cap and `reserve.totalUsage`, sees the inflated number.

## Preconditions

- A borrower already has scaled debt (here, 1000 at index 1.0).
- The usage index increases (here, to 2.0) before the next mint.
- The pool enforces `supplyCap` against `DebtToken.totalSupply()`.

## Attack walkthrough

1. Borrow 1000 at index 1.0. Scaled supply and real debt are both 1000.
2. Accrue the index to 2.0. Real debt becomes 2000. The scaled balance is still 1000.
3. Borrow 100 more. `amountScaled` is 50. `scaledBalanceIncrease` is 1000. `amountToMint` is 1050.
4. Scaled supply is 2050. `totalSupply()` returns 2050 × 2 = 4100. Real debt is 2100.
5. `canBorrow(400)` is false. 2100 + 400 = 2500, which is the cap.

## Diagrams

```mermaid
flowchart TD
    A["Borrow 1000 at index 1"] --> B["Index moves to 2 and real debt is 2000"]
    B --> C["Next mint adds 1000 of interest into the scaled supply"]
    C --> D["totalSupply rayMuls 2050 by 2 and reports 4100"]
    D --> E["Cap of 2500 rejects a 400 borrow that real debt still fits"]
```

## Impact

Borrowers are denied credit before the real debt reaches the cap. Here the refused amount is 400 against a 2500 cap while true debt is 2100. Any accounting that copies `totalSupply()` into `reserve.totalUsage` is high by the same 2000.

## Fix

**Scale only the borrowed principal in DebtToken.totalSupply.** `DebtToken` gets one new
counter, `_scaledPrincipalSupply`, appended after its last state variable. `mint()` adds
`amountScaled` to it, and `totalSupply()` multiplies that counter, not the whole scaled supply, by
the usage index. The interface, the per-user balances and the existing storage slots are
unchanged.

```diff
     address internal _lendingPool;
     mapping(address => uint256) internal userIndex;
-
+    uint256 internal _scaledPrincipalSupply; // FIX: scaled borrowed principal, tracked apart from minted interest
     function setLendingPool(address pool) external {
         require(_lendingPool == address(0), "pool set");
         _lendingPool = pool;
     }
 
     function totalSupply() public view override(ERC20Scaled) returns (uint256) {
-        return super.totalSupply().rayMul(ILendingPool(_lendingPool).getNormalizedDebt());
+        return _scaledPrincipalSupply.rayMul(ILendingPool(_lendingPool).getNormalizedDebt()); // FIX: only principal is scaled by the index
     }
 
     function mint(address onBehalfOf, uint256 amountScaled, uint256 poolUsageIndex) public virtual {
         ...
         if (positionIndex != 0 && positionIndex < poolUsageIndex) {
             scaledBalanceIncrease = rawDebtBalance.rayMul(poolUsageIndex) - rawDebtBalance.rayMul(positionIndex); // @> VULN: interest already expressed in index units is minted into the scaled supply
         }
-        uint256 amountToMint = amountScaled + scaledBalanceIncrease; // @> VULN: totalSupply() rayMuls this sum again, compounding the interest
-        // FIX: mint only `amountScaled`. Leave interest inside the usage index.
+        uint256 amountToMint = amountScaled + scaledBalanceIncrease; // unchanged: the balance still holds it, but totalSupply() no longer reads this sum
+        _scaledPrincipalSupply += amountScaled; // FIX: interest stays in the usage index, not in the supply
         _mint(onBehalfOf, uint256(amountToMint.toUint128()));
         userIndex[onBehalfOf] = poolUsageIndex;
     }
```

**Why it stops the exploit.** The harm comes from `totalSupply()` multiplying the 1000 of interest
that `mint()` folded into the scaled supply by the index a second time. With the fix the counter
holds only scaled principal: 1000 at index 1.0, plus 100 / 2 = 50 after the index doubles, so
`totalSupply()` returns 1050 × 2 = 2100, the real debt. The run's check that it reads the inflated
4100 reverts with `reported supply` and the run is rolled back. Replaying the same steps on the
patched token, `canBorrow(400)` is true and the 400 borrow goes through, landing exactly on the
2500 cap.

**Provenance.** Pashov Audit Group's recommendation for H-03: track the amount minted for
borrowed principal separately and normalize only that by the usage index in `totalSupply()`. The
May 2025 report is no longer in the `pashov/audits` repository and the protocol's repository is
private, so no fix commit could be checked. The PoC's own control (`FixedDebtToken`) instead stops
minting the interest at all; the patch follows the report, which keeps the per-user balances as
they are. This PoC's `DebtToken` has no `burn`; in the real contract `burn` would also decrement
the counter by the burned scaled principal.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol](patch/src/test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.sol);
[test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_patch.sol](test/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_supply_denies_a_borrow_that_fits` (control, original code) | PASS: reported 4100, real debt 2100, the 400 borrow is refused |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `reported supply`; replayed, the supply reads 2100 = real debt and the 400 borrow succeeds, reaching the 2500 cap |
| `test_patched_supplyTracksRealDebtAndCapStillBinds` (functionality) | PASS: two borrowers across index 1.0 → 1.5 → 2.0, reported supply equals real debt (600, 1200, 1800); 700 fits the cap, 701 reverts with `SupplyCapExceeded` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed token. "Go to the fix" stops on `totalSupply()` returning 2100 instead
of 4100.

## How to reproduce

```bash
cd 66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n_exp
forge test -vv
```

`test_exploit_inflated_supply_denies_a_borrow_that_fits` asserts reported 4100, real 2100, and a refused 400. `test_control_principal_only_mint_matches_real_debt` asserts the principal-only mint reports 2100 and allows the 400.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66344-h-03-debttoken-total-supply-is-inflated-pashov-audit-group-n.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- Blamed lines: `DebtToken.mint` scaled-balance increase and `DebtToken.totalSupply` rayMul, as quoted in that review
