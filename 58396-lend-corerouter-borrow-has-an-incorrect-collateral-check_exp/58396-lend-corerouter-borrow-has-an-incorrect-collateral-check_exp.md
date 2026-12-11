# Lend: `CoreRouter.borrow()` uses an incorrect collateral check

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable `borrow()` body is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L153 -->

## Root cause

In [`Lend-V2/src/LayerZero/CoreRouter.sol#L153`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L153), `borrow()` computes the correct hypothetical debt (`borrowed`, the total hypothetical USD debt) but then discards it, checking a separate `borrowAmount` that collapses to `0` on a first borrow. The vulnerable block is reproduced verbatim:

```solidity
(uint256 borrowed, uint256 collateral) =
    lendStorage.getHypotheticalAccountLiquidityCollateral(msg.sender, LToken(payable(_lToken)), 0, _amount);

LendStorage.BorrowMarketState memory currentBorrow = lendStorage.getBorrowBalance(msg.sender, _lToken);

uint256 borrowAmount = currentBorrow.borrowIndex != 0
    ? ((borrowed * LTokenInterface(_lToken).borrowIndex()) / currentBorrow.borrowIndex)
    : 0;

@>  require(collateral >= borrowAmount, "Insufficient collateral"); // checks borrowAmount (==0 on first borrow) instead of `borrowed`
```

On a first borrow in a market, `currentBorrow.borrowIndex == 0`, so the ternary yields `borrowAmount = 0`. The guard `collateral >= 0` is trivially true, so the solvency check is bypassed entirely — the correct check is `collateral >= borrowed`.

## Why it's exploitable here

1. The attacker supplies 100e18 of collateral, then calls `borrow()` for 1000e18 in a market where it has no prior borrow.
2. `getHypotheticalAccountLiquidityCollateral` correctly reports `borrowed = 1000e18` (the debt would exceed collateral), but `borrowAmount` collapses to `0`.
3. `require(collateral >= 0)` passes, and the router borrows the full 1000e18 out of honest suppliers' reserve and sends it to the attacker.
4. The attacker walks away with a wildly under-collateralized position — 900e18 net drained.

## Attack path

```mermaid
flowchart TD
  S0["Load caller's borrow state"]
  S1["Solvency check bypassed"]
  S2["Borrow from suppliers' reserve"]
  S3["Send full amount to attacker"]
  S4["Record the new debt"]
  H["1000e18 drained against 100e18 collateral"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L164** — Load caller's borrow state: Reads the caller's existing borrow record for this market; on a first borrow it is a zeroed record (`borrowIndex == 0`).
2. **L170** — Solvency check bypassed: Root cause: the guard checks `collateral >= borrowAmount` (0 on a first borrow) instead of `collateral >= borrowed`, so the solvency check is bypassed.
3. **L176** — Borrow from suppliers' reserve: With the check bypassed, CoreRouter calls the lToken to borrow the full 1000e18 out of honest suppliers' reserve.
4. **L179** — Send full amount to attacker: The full 1000e18 of borrowed underlying is transferred to the attacker, who posted only 100e18 of collateral.
5. **L185** — Existing-borrower record rescale: The if-branch rescales an existing borrower's principal by the interest index for record-keeping.
6. **L191** — Record the new debt: The else branch stores the new 1000e18 debt at the current borrow index, finalizing the unbacked position.
7. **L206** — Confirm the reserve drain: Reading the lToken reserve balance shows 1000e18 drained from honest suppliers against 100e18 of collateral.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58396-lend-corerouter-borrow-has-an-incorrect-collateral-check_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **post 100e18 collateral, borrow 1000e18, netting 900e18 drained from honest suppliers**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Check the borrower's collateral against the hypothetical debt itself.** `CoreRouter.borrow()`
now requires `collateral >= borrowed`, the debt `getHypotheticalAccountLiquidityCollateral`
computes for this borrow, and the `borrowAmount` expression that rescaled it by the market's
borrow index is removed (its three lines become a comment, so the rest of the function keeps its
line numbers). `currentBorrow` is still read: the record update after the borrow needs it.
Storage layout and interface are unchanged.

```diff
         LendStorage.BorrowMarketState memory currentBorrow = lendStorage.getBorrowBalance(msg.sender, _lToken);
 
-        uint256 borrowAmount = currentBorrow.borrowIndex != 0
-            ? ((borrowed * LTokenInterface(_lToken).borrowIndex()) / currentBorrow.borrowIndex)
-            : 0;
+        // FIX: `borrowed` is already the hypothetical total USD debt including this borrow.
+        // The old `borrowAmount` rescaled it by this market's borrow index and was 0 on a
+        // first borrow (currentBorrow.borrowIndex == 0), so the check never bit.
 
-        require(collateral >= borrowAmount, "Insufficient collateral"); // @> VULN: checks `collateral >= borrowAmount` (==0 on first borrow) instead of `collateral >= borrowed`; solvency check bypassed
+        require(collateral >= borrowed, "Insufficient collateral"); // FIX: compare collateral with the hypothetical debt itself
```

**Why it stops the exploit.** The attack relies on the guard comparing collateral with a value
that is 0 on a first borrow. With the fix the guard sees the real figures:
`getHypotheticalAccountLiquidityCollateral` returns `borrowed = 1000e18` against
`collateral = 100e18`, so `borrow()` reverts with `Insufficient collateral` before the lToken pays
anything out. The attacker receives nothing, no debt is booked and the lToken reserve keeps all
2000e18 of the honest suppliers' lUSD. The fix also removes the finding's second problem: for an
existing borrower the old check scaled a USD total by one market's interest index, which is not a
meaningful debt figure either.

**Provenance.** Sherlock issue
[#1010](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/1010) (H-27)
recommends comparing the `collateral` and `borrowed` values returned by
`getHypotheticalAccountLiquidityCollateral` directly and removing the borrow-index recalculation
from the check; the patch does exactly that. LEND confirmed the issue ("Will Fix") and Sherlock
links a fix commit (`tenfinance/Lend-V2@8df0853`), but that repository is not public, so the
shipped change could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check.sol](patch/src/test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check.sol);
[test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check_patch.sol](test/58396-lend-corerouter-borrow-has-an-incorrect-collateral-check_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58396-lend-corerouter-borrow-has-an-incorrect-collateral-check_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zeroBorrowIndexBypass_drainsReserve` (control, original code) | PASS: 100e18 collateral posted, 1000e18 borrowed, reserve drained by 1000e18, net 900e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Insufficient collateral`; reserve keeps 2000e18, attacker receives 0, no debt booked |
| `test_patched_collateralizedFirstBorrowWorks` (functionality) | PASS: first borrows of 80e18 and 100e18 against 100e18 collateral are paid and booked; 100e18 + 1 wei is refused |
| `test_patched_repeatBorrowerStillChecked` (functionality) | PASS: a second borrow (existing-borrower branch) of 30e18 after 50e18 is paid and the principal becomes 80e18; a 1000e18 borrow is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `borrow()`. "Go to the fix" stops on the solvency check that now
refuses the borrow.
