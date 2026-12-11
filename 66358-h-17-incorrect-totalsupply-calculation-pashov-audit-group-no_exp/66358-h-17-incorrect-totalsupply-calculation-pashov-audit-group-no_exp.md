# Regnum Aurum 66358: totalSupply rayMuls raw principal and a borrower takes 100 assets

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.md -->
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

This AuditVault id is 66358. The same Pashov H-17 text is also filed under the other id. Both reductions use the quoted `totalSupply` line and the same numbers.

## Remediation

Normalize balances when they are minted, and do not `rayMul` the raw sum by the current index. If a per-user index is the interest model, sum `principal * currentIndex / userIndex` instead.

## Fix

**Compute totalSupply from normalized shares, not raw principal.** RToken gains one state
variable, `_scaledSupply`, appended after the last existing one: every mint adds its principal
divided by the lender's entry index (`amount.rayDiv(index)`, with a `rayDiv` helper added to
`WadRayMath`), and `totalSupply` rayMuls that normalized sum by the current index instead of the
raw principal sum. The per-lender principal, the entry index, `fairClaims` and the external
interface are unchanged.

```diff
     function rayMul(uint256 a, uint256 b) internal pure returns (uint256) {
         return (a * b + HALF) / RAY;
     }
+
+    function rayDiv(uint256 a, uint256 b) internal pure returns (uint256) {
+        return (a * RAY + b / 2) / b;
+    }
 }
@@
     address public bob;
+    uint256 internal _scaledSupply; // FIX: sum of normalized shares (principal / entry index)
@@
     function totalSupply() public view override(ERC20, IERC20) returns (uint256) {
-        return super.totalSupply().rayMul(ILendingPool(_lendingPool).getNormalizedIncome()); // @> VULN: raw principal supply is scaled by the current index
+        return _scaledSupply.rayMul(ILendingPool(_lendingPool).getNormalizedIncome()); // FIX: scale the normalized supply, not raw principal
     }
 
     function mintPrincipal(address to, uint256 amount, uint256 index) external {
         _mint(to, amount);
+        _scaledSupply += amount.rayDiv(index); // FIX: normalize the share at the entry index
         userIndex[to] = index;
```

**Why it stops the exploit.** Alice's 100 at index 1 becomes 100 normalized shares and Bob's 100
at index 2 becomes 50, so at index 2 `totalSupply` returns 150 × 2 = 300, equal to `fairClaims`.
The borrower's gap `totalSupply() - fairClaims()` is 0 and the pool transfers nothing. The run's
check that supply reads the inflated 400 (`require(rToken.totalSupply() == 400e18, "supply")`)
reverts with `supply`, the whole run is rolled back, and the pool keeps its 300 AST.

**Provenance.** Pashov Audit Group's recommendation for H-17: normalize the shares so the total
supply can be calculated directly. The original review (`team/md/RegnumAurum-security-review_2025-05-06.md`)
is no longer in the [pashov/audits](https://github.com/pashov/audits) repository and the Regnum
Aurum contracts repository is private, so no fix commit could be checked. This PoC's RToken keeps
raw principal plus an entry index per lender, which `fairClaims` uses, so the patch normalizes the
supply side with a running sum rather than rewriting the balances; summing
`principal × currentIndex / userIndex` gives the same total.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol](patch/src/test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol);
[test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_patch.sol](test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_inflated_supply_is_borrowed` (control, original code) | PASS: totalSupply 400e18, fair claims 300e18, 100e18 taken, pool left with 200e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `supply`; pool keeps 300e18, nothing taken; rebuilt by hand, totalSupply = fairClaims = 300e18 and the borrow transfers 0 |
| `test_patched_totalSupplyTracksFairClaims` (functionality) | PASS: 100 at index 1, 150 at index 1.5, 210 after a second lender enters at 1.5, 420 at index 3, always equal to `fairClaims` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed RToken. "Go to the fix" stops in `totalSupply` as the borrower reads it.

## How to reproduce

```bash
cd 66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.md
- Pashov Regnum Aurum review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md
- The finding file has no genome frontmatter. The report body says Impact Medium and Likelihood High. AuditVault records impact HIGH.

