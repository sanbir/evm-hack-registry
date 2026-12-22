# DEToken charges interest on the tokens a deposit just minted and pays out 210 extra RToken

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 210 RToken paid above the 2,100 fair claim. The books record a 2,100 deposit while the token balance is 2,310 |
| **Vulnerable contract** | `DEToken._update` |
| **Attacker EOA** | `0x1bfba3e96247449f9385c120d5fef8217550f992` (the depositor) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Mint updates the deposit before interest, so the new tokens earn a full period |

## TL;DR

`DEToken._update` runs on every mint. It adds `amount` to `_userDeposits` and only then computes interest from the pool index. A user who already has 1,000 deposited, with the index 10% stale, deposits another 1,000. The pool means to mint 1,100 (the new 1,000 plus 100 interest on the old balance). `_update` first raises the deposit to 2,100 and then mints 10% of that, which is 210. Redemption pays the raw token balance, 2,310 RToken. Skipping mint and burn inside `_update` pays 2,100.

## Background

Pashov Audit Group's 26 June 2025 review of Regnum Aurum, C-01. `_update` is the ERC-20 hook for mint, burn, and transfer. The stability pool deposit calls `deToken.mint` and then `setUserDeposit` with the amount it calculated itself. The report is marked resolved. The recommended change is to skip the mint and burn cases inside `_update`.

## The vulnerable code

```solidity
if (to != address(0) && to != from) {
    // @> VULN: the minted amount is added to the deposit before interest, so the new tokens earn a full period
    _userDeposits[to] += amount;
    ...
    uint256 rawInterestAmountToMint = rawAmountWithInterest - currentBalance;
    if (rawInterestAmountToMint > 0) {
        _userIndexes[to] = currentIndex;
        _scaledTotalSupply += rawInterestAmountToMint;
        interestMinted += rawInterestAmountToMint;
        _mint(to, rawInterestAmountToMint);
    }
}
```

The index is stored at 1e27 and the pool index is 1.1e27. `rayMul` is `a * b / 1e27`. On a 2,100 balance that is 210.

## Root cause

Interest is a function of the balance at the start of the period. Adding the minted amount first makes the new deposit, and the interest that was already included in the mint, earn the same period again. `setUserDeposit` then writes the pool's intended 2,100 over `_userDeposits`, but the ERC-20 balance stays at 2,310 because the extra mint already happened.

## Preconditions

- The user has a 1,000 deposit and a deToken index of 1e27.
- The rToken index and the pool index are both 1.1e27.
- The user deposits another 1,000. The pool's own interest math on the old balance is 100, so it mints 1,100 and intends the new deposit to be 2,100.

## Attack walkthrough

1. Seed the 1,000 deposit and approve the pool.
2. `deposit(1000)` pulls 1,000 RToken and calls `mint` with 1,100.
3. `_update` adds 1,100 to the deposit, then mints 210 more interest.
4. `setUserDeposit` stores 2,100. The token balance is 2,310.
5. `redeem` pays 2,310 RToken. The fair payment is 2,100. The difference is 210.
6. The control does not run the interest path on mint. The user is paid 2,100 and the pool keeps the 210.

## Diagrams

```mermaid
flowchart TD
    A["User has 1,000 deposited and the index is 10 percent stale"] --> B["deposit mints 1,100: 1,000 new plus 100 fair interest"]
    B --> C["VULN adds that 1,100 to the deposit before interest"]
    C --> D["10 percent of 2,100 is minted as another 210"]
    D --> E["Books say 2,100 but the token balance is 2,310"]
    E --> F["Redeem pays 2,310 RToken"]
    B --> G["Control skips interest inside mint"]
    G --> H["Control pays the fair 2,100"]
```

## Impact

The depositor receives 2,310 RToken against a 2,100 claim. The extra 210 is interest charged on tokens that were minted in the same call. The pool's RToken balance is short that 210 relative to the control. Repeating the deposit while an index delta is open mints the same extra interest on every new amount.

## Remediation

Do not update `_userDeposits` or mint interest from `_update` when `from` or `to` is the zero address. Leave deposit accounting to `setUserDeposit`, which already receives the interest the pool calculated.

## Fix

**Skip deposit and interest bookkeeping in DEToken._update for mint and burn.** Each branch
condition gains a non-zero check on the other side of the transfer, so `_userDeposits` and the
interest mint run only for transfers. Mint and burn only move `balanceOf` and `totalSupply`;
the pool's `setUserDeposit` books the deposit. Skipping the mint branch also stops the mint from
moving the user's deToken index, so `StabilityPool.deposit` now calls
`deToken.setUserIndex(msg.sender, latestUserIndex)` after `setUserDeposit`, as the real
`StabilityPool._deposit` does, and DEToken gets that one-line setter. No state variable changes
and no existing function's interface changes.

```diff
+    // FIX: the pool sets the user's index after each deposit, as the real StabilityPool does
+    function setUserIndex(address user, uint256 index) external {
+        _userIndexes[user] = index;
+    }
+
     function _update(address from, address to, uint256 amount) internal {
-        if (from != address(0) && from != to) {
+        if (from != address(0) && to != address(0) && from != to) { // FIX: burn leaves the deposit to setUserDeposit
             _userDeposits[from] -= amount;
         }
-        if (to != address(0) && to != from) {
-            // @> VULN: the minted amount is added to the deposit before interest, so the new tokens earn a full period
+        if (to != address(0) && from != address(0) && to != from) { // FIX: mint leaves the deposit to setUserDeposit
+            // Transfers only: the deposit and the interest for a mint come from the pool's setUserDeposit
             _userDeposits[to] += amount;
```

```diff
         deToken.mint(msg.sender, rawAmount + rawInterestAmountToMint);
         deToken.setUserDeposit(msg.sender, newUserDepositAmount);
+        deToken.setUserIndex(msg.sender, latestUserIndex); // FIX: the mint no longer moves the index
     }
```

**Why it stops the exploit.** The attack relies on `deposit` minting 1,100 through `_update`,
which first raised the deposit to 2,100 and then minted 10% of it, 210, as interest. With the
fix the mint skips that branch: the balance goes from 1,000 to 2,100, `interestMinted` stays 0,
and `setUserDeposit` books 2,100, so `_scaledTotalSupply` is 2,100 too. The Exploit's own
`require(mintedInterest == 210 ether, "interest")` then fails and `run()` reverts. Made step by
step by an honest user, the same deposit redeems the fair 2,100 RToken and the pool keeps 18,900.
`setUserIndex` moves the user's index to 1.1e27 in that deposit, so the 100 of interest is
credited once: a second deposit of 1,000 at the same index adds exactly 1,000, and three more
1-wei deposits add exactly 3 wei. Without the `setUserIndex` call the index would stay at 1e27
and every later deposit would credit the 10% gap again.

**Provenance.** Pashov's C-01 recommends skipping the mint and burn cases inside `_update`. The
finding is marked Resolved, but the fix commit is in a private repository. The original
2025-06-26 report is no longer in the master tree of `pashov/audits` (only the 2025-08-12 and
later Regnum Aurum reviews are there, and none of them shows `DEToken._update`), so this patch
follows the recommendation as quoted in the finding. The `setUserIndex` call comes from the real
`StabilityPool._deposit`, which the finding quotes; this PoC's model had left it out because the
vulnerable mint branch moved the index. The burn branch gets the same check; this model's
`redeem` burns through `forceBurn`, which does not call `_update`, so that half is not exercised
by the PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash.sol](patch/src/test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash.sol);
[test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash_patch.sol](test/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deposit_mints_210_extra_interest` (control, original code) | PASS: redeems 2,310 RToken against a 2,100 booked deposit; pool left with 18,690 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `interest`; no RToken paid, no deToken or interest minted |
| `test_patched_depositWithInterestRedeemsFair2100` (functionality) | PASS: balance, booked deposit and `_scaledTotalSupply` all 2,100; redeems 2,100, pool keeps 18,900 |
| `test_patched_repeatDepositCreditsNoSecondInterest` (functionality) | PASS: after the 2,100 deposit, another 1,000 and three 1-wei deposits give 3,100 ether + 3 wei in balance, booked deposit and `_scaledTotalSupply`; no interest minted; redeems exactly that |
| `test_patched_firstDepositStillWorks` (functionality) | PASS: a first deposit of 500 mints and books 500 and sets the index; a second of 300 adds 300; redeems 800 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed DEToken. "Go to the fix" stops on the `_update` condition that the
mint now skips.

## How to reproduce

```bash
cd 66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash_exp
forge test -vv
```

`test_exploit_deposit_mints_210_extra_interest` asserts a 2,310 redemption, a 2,100 booked deposit, and a pool shortfall of 210. `test_control_skip_mint_in_update_pays_2100` asserts the fair 2,100 payment. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66498-c-01-update-inside-detoken-causes-incorrect-accounting-pash.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
