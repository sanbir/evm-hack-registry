# Regnum Aurum 66179: totalSupply rayMuls raw principal and a borrower takes 100 assets

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 assets borrowed against a reported supply of 400. Fair claims are 300. The pool is left with 200 |
| **Vulnerable contract** | `RToken.totalSupply` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Raw principal scaled by the current liquidity index |

## TL;DR

Lender balances are raw principal, and each lender has an entry index. Alice deposited 100 at index 1. Bob deposited 100 at index 2. At index 2 their fair claims are 200 and 100. `totalSupply` does `rawSupply.rayMul(currentIndex)` and reports 400. A consumer that treats the gap as borrowable transfers 100 assets out of the 300 that back those claims.

## The vulnerable code

```solidity
function totalSupply() public view override(ERC20, IERC20) returns (uint256) {
    return super.totalSupply().rayMul(ILendingPool(_lendingPool).getNormalizedIncome()); // @> VULN: raw principal supply is scaled by the current index
}
```

The review says the raw balances are not normalized, so multiplying by the index overstates supply. The fix is to store normalized shares and let `totalSupply` be their sum, or to scale each balance by `currentIndex / userIndex` and sum those.

## Root cause

`super.totalSupply()` is the sum of principals. Interest belongs in `currentIndex / userIndex` per account. One global `rayMul` applies Alice's index growth to Bob's principal as well.

## Preconditions

- Alice principal 100 at user index 1e27. Bob principal 100 at user index 2e27.
- `getNormalizedIncome` is 2e27.
- The pool holds 300 underlying, which is the fair claim total.
- A borrower may take `totalSupply() - fairClaims()`.

## Attack walkthrough

1. Mint both principals and move the index to 2.
2. `totalSupply` returns 400. `fairClaims` returns 300.
3. The pool transfers the 100 gap to the caller.
4. 200 underlying remains against 300 of claims.

## Diagrams

```mermaid
flowchart TD
    A["Alice 100 at index 1 and Bob 100 at index 2"] --> B["Income index moves to 2"]
    B --> C["VULN totalSupply rayMuls raw 200 into 400"]
    C --> D["Fair claims are 300"]
    D --> E["Borrower takes the 100 gap"]
    E --> F["Pool left with 200 against claims of 300"]
```

## Impact

Every function that treats `totalSupply` as assets owed will be 100 too high in this state. The borrower in this run removes 100 underlying that was backing Alice and Bob. Later withdrawals cannot all pay the fair claim.

This AuditVault id is 66179. The same Pashov H-17 text is also filed under the other id. Both reductions use the quoted `totalSupply` line and the same numbers.

## Remediation

Normalize balances when they are minted, and do not `rayMul` the raw sum by the current index. If a per-user index is the interest model, sum `principal * currentIndex / userIndex` instead.

## Fix

**Track normalized shares and scale them, not the raw principal, in totalSupply.** `RToken`
gains one variable, `_scaledSupply`, appended after the last existing one. `mintPrincipal` adds
each principal divided by its entry index to it, and `totalSupply` multiplies that sum by the
current index instead of the raw principal sum. No existing variable moves, and the interface,
the per-user principal and `userIndex` are as before.

```diff
     address public bob;
+    uint256 internal _scaledSupply; // FIX: sum of normalized shares (principal / entry index), appended after the last variable
 
     constructor(ILendingPool pool) {
         _lendingPool = pool;
     }
 
     function totalSupply() public view override(ERC20, IERC20) returns (uint256) {
-        return super.totalSupply().rayMul(ILendingPool(_lendingPool).getNormalizedIncome()); // @> VULN: raw principal supply is scaled by the current index
+        return _scaledSupply.rayMul(ILendingPool(_lendingPool).getNormalizedIncome()); // FIX: scale normalized shares, not raw principal
     }
 
     function mintPrincipal(address to, uint256 amount, uint256 index) external {
         _mint(to, amount);
         userIndex[to] = index;
+        _scaledSupply += amount * WadRayMath.RAY / index; // FIX: normalize the principal at its entry index
         if (alice == address(0)) alice = to;
         else bob = to;
     }
```

**Why it stops the exploit.** The borrower takes `totalSupply() - fairClaims()`. With the fix,
Alice's 100 at index 1 counts as 100 shares and Bob's 100 at index 2 as 50, so at index 2
`totalSupply` reports 150 × 2 = 300, the same as the fair claims (200 + 100). The gap is 0, the
pool transfers 0 AST, and the run's check that supply was inflated to 400e18 reverts with
`supply`. The whole run is rolled back: the pool keeps its 300 AST and the borrower holds none.

**Provenance.** Pashov Audit Group's recommendation for H-17: normalize the shares so the total
supply can be computed from them. The review records no fix commit, and the original report is
no longer in the pashov/audits repository. The PoC's `RToken` keeps principal plus a per-user
entry index, and its `fairClaims()` and the borrow path read that principal, so instead of
rewriting the balances the patch adds the normalized-share sum next to them. Scaling that sum by
the current index equals summing `principal * currentIndex / userIndex`, the second option in the
Remediation above. The same H-17 text in the review also names `DebtToken`, which this PoC does
not model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol](patch/src/test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol);
[test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_patch.sol](test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_inflated_supply_is_borrowed` (control, original code) | PASS: totalSupply 400e18, fair claims 300e18, 100e18 taken |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `supply`; the pool keeps 300e18, the borrower gets 0; rebuilt state reports totalSupply 300e18 and the borrow moves nothing |
| `test_patched_totalSupplyTracksFairClaims` (functionality) | PASS: one lender accrues 100 → 150 at index 1.5; with a second lender at 1.5, supply is 450 and then 900 at index 3, equal to the fair claims |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed RToken. "Go to the fix" stops on `totalSupply` scaling the 150
normalized shares to 300 when the borrower reads it.

## How to reproduce

```bash
cd 66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.md
- Pashov Regnum Aurum review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- The finding file has no genome frontmatter. The report body says Impact Medium and Likelihood High. AuditVault records impact HIGH.

