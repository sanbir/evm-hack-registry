# Ammplify — H-6: First-deposit share inflation steals compounded maker deposits

> **Vulnerability classes:** rounding-direction · frontrun · first-deposit · integer-bounds

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt). PoC:
> [test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp_exp.sol](test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp.md -->
<!-- date: 2025-09 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `sector/lending` · `platform/sherlock` · `rounding-direction` · `frontrun` · `first-deposit`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — victim mints 0 shares; attacker redeems their full deposit |
| **Protocol** | Ammplify (itos-finance) |
| **Vulnerable code** | Compound share mint rounds down; only min **liquidity** enforced, not min **shares** |
| **Bug class** | ERC-4626-style first depositor inflation on per-segment vaults |
| **Finding** | Sherlock 2025-09-ammplify · #63172 / issue 417 · panprog (+ others) |
| **Report** | [sherlock-audit/2025-09-ammplify-judging](https://github.com/sherlock-audit/2025-09-ammplify-judging) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Each compounded segment acts as a vault with `shares = liq * totalShares / totalLiq` (floor).
2. Attacker seeds min liquidity, donates, shrinks to 1 share, donates again.
3. Victim’s large deposit mints **0 shares**; Uniswap/vault liq still increases.
4. Attacker redeems the sole share and steals the victim’s assets.

---

## The vulnerable code

```solidity
shares = (liq * totalShares) / totalLiq; // @> VULN: rounds down after inflation
// min check only on target liquidity, not shares
```

---

## Root cause

Floor division on share mint plus donation-inflatable total liquidity. Minimum liquidity is not a minimum-share guard.

## Preconditions

- Empty (or attacker-controlled) segment the victim is about to enter.

## Attack walkthrough

1. Attacker deposits `MIN_LIQ`, donates, shrinks to 1 share.
2. Second donation ≈ victim size → 1 share worth ≫ deposit.
3. Victim deposits 300e18 → 0 shares.
4. Attacker `redeemAll` takes vault including victim funds.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vault segment
    participant U as Victim
    A->>V: deposit MIN_LIQ
    A->>V: donate inflate price
    A->>V: shrink to 1 share
    A->>V: donate ~victim size
    U->>V: deposit 300e18
    Note over V: mints 0 shares floor
    A->>V: redeemAll steals deposit
```

## Impact

Full loss of victim deposit on any empty compounded segment (many segments → many attack surfaces).

## Fix

**Mint and burn compounding shares against virtual shares and virtual liquidity.** Every
deposit, shrink and redeem in `CompoundSegment` now uses
`(totalShares + VIRTUAL_SHARES) / (totalLiq + VIRTUAL_LIQ)`, with `VIRTUAL_SHARES = 2^32 - 1`
and `VIRTUAL_LIQ = 1`, and the 1:1 first-deposit branch is gone. The two values are constants:
the storage layout and the interface are unchanged. This is the accounting Ammplify shipped in
`LiqWalker` ([AmmplifyPublic commit 7d2f5fa](https://github.com/itos-finance/AmmplifyPublic/commit/7d2f5fadc898c3ccbf9b1ab7e31bbd2387bea4b1)).

```diff
     uint256 public constant MIN_LIQ = 1e6; // min target liquidity (NOT min shares)
+    // FIX: virtual share accounting against inflation attacks (Ammplify LiqWalker)
+    uint256 public constant VIRTUAL_LIQ = 1;
+    uint256 public constant VIRTUAL_SHARES = type(uint32).max;
 
     constructor(MockToken a) {
         asset = a;
     }
 
     /// @notice Deposit `liq` units; mint shares rounding down (vulnerable).
     function deposit(address to, uint256 liq) external returns (uint256 shares) {
         require(liq >= MIN_LIQ, "min liq"); // only min liquidity, not min shares
         // Pull tokens representing liquidity
         require(asset.transferFrom(msg.sender, address(this), liq), "pull");
 
-        if (totalShares == 0) {
-            shares = liq; // 1:1 first deposit
-        } else {
-            // Source: Ammplify src/walkers/Liq.sol share mint (compound path)
-            // FIX: enforce min shares / virtual offsets (ERC4626-style)
-            shares = (liq * totalShares) / totalLiq; // @> VULN: rounds down — after donation share price inflates so victim mints 0 shares
-        }
+        // Source: Ammplify src/walkers/Liq.sol share mint (compound path)
+        // FIX: every deposit, the first included, mints against virtual shares/liq
+        shares = (liq * (totalShares + VIRTUAL_SHARES)) / (totalLiq + VIRTUAL_LIQ); // FIX: rounding a deposit to 0 shares now needs a donation over 2^32x its size
         totalLiq += liq;
         totalShares += shares;
         sharesOf[to] += shares;
     }
 
     /// @dev Donation inflates totalLiq without minting shares (uniswap flash/donate).
     function donate(uint256 amt) external {
         require(asset.transferFrom(msg.sender, address(this), amt), "donate");
         totalLiq += amt;
     }
 
     /// @notice Shrink attacker position to exactly `keepShares` (adjustMaker leave-min-share).
     function shrinkToShares(address who, uint256 keepShares) external {
         require(totalShares > 0 && keepShares > 0, "empty");
         uint256 have = sharesOf[who];
         require(have >= keepShares, "shares");
         uint256 burn = have - keepShares;
         if (burn > 0) {
-            uint256 liqOut = (burn * totalLiq) / totalShares;
+            uint256 liqOut = (burn * (totalLiq + VIRTUAL_LIQ)) / (totalShares + VIRTUAL_SHARES); // FIX: same virtual offsets on the way out
             sharesOf[who] = keepShares;
             totalShares -= burn;
             totalLiq -= liqOut;
             asset.transfer(who, liqOut);
         }
     }
 
     function redeemAll(address who) external returns (uint256 liqOut) {
         uint256 s = sharesOf[who];
         if (s == 0) return 0;
-        liqOut = (s * totalLiq) / totalShares;
+        liqOut = (s * (totalLiq + VIRTUAL_LIQ)) / (totalShares + VIRTUAL_SHARES); // FIX: same virtual offsets on the way out
```

**Why it stops the exploit.** The attack needs one real share to be worth more than the
victim's deposit. With the fix, the attacker's single share sits next to 2^32 - 1 virtual
shares that also own part of every donation: after the shrink that share is worth about 232
wei, and after the 300e18 + 1 donation about 7e10 wei. The victim's 300e18 therefore mints
4,294,967,281 shares, not 0, and the run's own check `require(victimShares == 0)` reverts with
`victim should get 0 shares`; the whole run is rolled back. Played without that check, the
victim redeems 299.99999997613e18 of the 300e18 and the attacker gets back 0.99999907e18 of
the 301e18 it put in.

**Provenance.** The finding suggests virtual balances as in OpenZeppelin's ERC4626, or a
minimum share balance. Ammplify's public repository shows the response in
`src/walkers/Liq.sol`: commits `e1b6725` ("share inflation") and `fdc9dba` first offset only the
first mint, then
[7d2f5fa](https://github.com/itos-finance/AmmplifyPublic/commit/7d2f5fadc898c3ccbf9b1ab7e31bbd2387bea4b1)
("Switch to proper virtual share accounting") added `VIRTUAL_LIQ = 1` and
`VIRTUAL_SHARES = type(uint32).max` to both the add and the remove path of compounding Maker
liquidity; that code is still on `main`. The patch uses the same constants in the PoC's reduced
segment, applies them to `shrinkToShares` and `redeemAll` as Ammplify does on removal, and
drops the first-deposit branch as Ammplify did. Ammplify also counts uncollected fees as
equivalent liquidity, which the reduction does not model. The Sherlock judging repository
returned 404, so the link between the issue and these commits comes from the code history,
not from a sponsor comment.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp.sol](patch/src/test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp.sol);
[test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp_patch.sol](test/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_victimGetsZeroSharesAttackerSteals` (control, original code) | PASS: victim mints 0 shares, loses 300e18; attacker redeems more than 300e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim should get 0 shares`; the segment holds 0, nothing redeemed |
| `test_patched_inflationStepsLeaveVictimWhole` (same steps without the run's checks) | PASS: victim mints 4,294,967,281 shares and redeems 299.99999997613e18; attacker gets back 0.99999907e18 of 301e18 |
| `test_patched_depositAndRedeemProRata` (functionality) | PASS: 100e18 and 200e18 deposits plus 10% yield redeem as 110e18 (minus 1 wei) and 220e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed segment. "Go to the fix" stops on the victim's mint, which now
prices the deposit against the virtual shares.

## Sources

- [AuditVault finding #63172](https://github.com/Auditware/AuditVault/blob/main/findings/63172-h-6-user-can-lose-all-funds-when-creating-or-increasing-comp.md)
- [Sherlock judging #417](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/417)
- Reduced source: `src/walkers/Liq.sol` share mint; `src/facets/Maker.sol` min liq
