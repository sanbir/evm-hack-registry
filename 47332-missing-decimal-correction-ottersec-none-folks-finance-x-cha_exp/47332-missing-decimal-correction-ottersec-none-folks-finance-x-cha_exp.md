# Folks Finance — collateral value skips token decimals

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Folks Finance x-chain |
| **Finding** | OtterSec, May 2024, AuditVault 47332 |
| **Vulnerable code** | price is `amount * price` with no `10**decimals` |
| **Harm** | 1 DAI borrows 4e11 USDC. The decimal-corrected cap is 0.4 USDC. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

DAI has 18 decimals and USDC has 6. The oracle price is 1 USD per whole token, and the value function never divides by `10**decimals`. One DAI is therefore worth `1e18`. At a 40% collateral factor the borrow cap is `4e17`.

That cap is compared to raw USDC units, so it authorizes `4e17` atomic USDC, which is `4e11` whole USDC. The report's identity: `4e11 * 1e6 = 0.4 * 1e18`. The corrected cap is `0.4 * 1e6 = 4e5` atomic USDC, which is 0.4 USDC. The pool was holding exactly the buggy cap, and the borrow empties it.

## The vulnerable code

```solidity
function valueOf(address, uint256 amount) public pure returns (uint256) {
    // @> VULN: amount is not divided by 10**decimals.
    return amount * PRICE;
}
```

`borrowCapacity` is that value times 40 / 100. The corrected capacity divides the DAI amount by `1e18`, applies 40%, and scales back to 6 decimals.

## Root cause

Token amounts and USD values are added in different scales. The high-decimal collateral is treated as a huge USD balance, and the low-decimal debt is drawn in raw units against that balance.

## Preconditions

Collateral factor 40%. Price of both tokens is 1 USD. The pool holds at least `4e17` atomic USDC, which is the lenders' cash in this run. The borrower posts 1 DAI. No second block.

## Attack walkthrough

1. The pool holds `4e17` atomic USDC, credited to the lender.
2. Deposit `1e18` DAI.
3. `valueOf` returns `1e18`. Capacity is `4e17`.
4. The corrected capacity is `4e5` atomic USDC.
5. Borrow `4e17`. The pool's USDC balance is 0.
6. The borrower holds `4e11` whole USDC against 1 DAI of collateral.

## Diagrams

```mermaid
flowchart TD
    A["1 DAI is priced as 1e18"] --> B["40 percent cap is 4e17"]
    B --> C["VULN: cap is not scaled by USDC decimals"]
    C --> D["Borrow 4e11 USDC"]
    D --> E["Lender cash falls to 0"]
    E --> F["Corrected cap is 0.4 USDC"]
```

## Impact

The borrower draws `4e11` USDC (`4e17` atomic) against 1 DAI. The fair draw is 0.4 USDC (`4e5` atomic). The lenders' cash in this pool is taken in full.

## Remediation

Divide the price product by `10**decimals` for each token before comparing collateral and debt.

## Fix

**Divide token values by 10\*\*decimals and compare the borrow in USD.** `valueOf` returns
`amount * PRICE * 1e18 / 10**decimals`, a USD value with 18 decimals, and `borrow` values the
requested USDC with it before comparing to the capacity. Nothing else changes: the storage layout
and the function names and arguments are as before (`valueOf` reads `decimalsOf`, so it is now
`view` instead of `pure`).

```diff
-    function valueOf(address, uint256 amount) public pure returns (uint256) {
-        // @> VULN: amount is not divided by 10**decimals.
-        return amount * PRICE;
+    function valueOf(address token, uint256 amount) public view returns (uint256) {
+        // FIX: PRICE is per whole token, so divide by 10**decimals (USD value, 18 decimals).
+        return amount * PRICE * 1e18 / (10 ** decimalsOf[token]);
     }
 
     function borrowCapacity(address user) public view returns (uint256) {
         return valueOf(dai, collateral[user]) * 40 / 100;
     }
 
     function borrow(uint256 amount) external {
-        require(amount <= borrowCapacity(msg.sender), "cap");
+        require(valueOf(usdc, amount) <= borrowCapacity(msg.sender), "cap"); // FIX: compare USD values
         require(amount <= Token(usdc).balanceOf(address(this)), "cash");
         Token(usdc).transfer(msg.sender, amount);
     }
```

**Why it stops the exploit.** 1 DAI is now worth `1e18` ($1.00 at 18 decimals) and the 40%
capacity is `4e17`, i.e. $0.40. The exploit still reads `4e17` and asks to borrow that many atomic
USDC, but `valueOf(usdc, 4e17)` is `4e29` ($4e11), far above $0.40, so `borrow` reverts with `cap`.
The run is rolled back: the pool keeps all `4e17` USDC and the borrower keeps its 1 DAI. An honest
borrower can still draw exactly `4e5` atomic USDC (0.4 USDC); `4e5 + 1` reverts.

**Provenance.** OtterSec reports the issue fixed in commit 333bcf7. That commit is not in the
public repository, but the shipped code applies the same rule: every collateral and borrow balance
is priced with `MathUtils.calcAssetDollarValue`, `amount.mulDiv(price, 10 ** decimals)`, using
per-pool decimals stored by `OracleManager`
([MathUtils.sol](https://github.com/Folks-Finance/xchain-contracts/blob/main/contracts/hub/libraries/MathUtils.sol)).
The patch brings that rule to this PoC's `Pool`: both sides of the cap check are USD values. With
at most 18 decimals the scaling here is exact; Folks additionally rounds the borrow side up.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha.sol](patch/src/test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha.sol);
[test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha_patch.sol](test/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_one_dai_borrows_4e11_usdc` (control, original code) | PASS: borrowed `4e17` atomic USDC, fair cap `4e5`, pool emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `cap`; pool keeps `4e17` USDC, borrower gets 0; the attempted borrow is worth `4e29` (18-decimal USD) |
| `test_patched_borrowUpToFairCapacity` (functionality) | PASS: capacity $0.40; `4e5 + 1` reverts with `cap`; borrowing `4e5` (0.4 USDC) succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the cap check that now values the
borrow in USD and reverts.

## How to reproduce

```bash
cd 47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47332-missing-decimal-correction-ottersec-none-folks-finance-x-cha.md
- OtterSec report: https://github.com/Folks-Finance/audits/blob/main/OtterSec%20-%20Audit%20of%20XChain%20Lending%20-%20May%202024.pdf
