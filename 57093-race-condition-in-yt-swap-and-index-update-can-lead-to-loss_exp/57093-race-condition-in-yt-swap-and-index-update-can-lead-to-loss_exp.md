# FIVA: a swap between the minter index update and the pool index update sticks 100 PT

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/price-calculation

> **Reproduction:** cheatcode-free local synthetic of the FunC index race. No warp: the minter index is 1.2 and the pool index is still 1.1 in the same transaction. Full trace: [output.txt](output.txt). PoC: [test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss_exp.sol](test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `severity/high` · Trail of Bits FIVA, May 2025. The original handlers are FunC; the index split is the same.

## Key info

| | |
|---|---|
| **Protocol** | FIVA yield tokenization |
| **Finding** | Trail of Bits, AuditVault 57093, high |
| **Vulnerable code** | Pool `ytOut = syOut * poolIndex / DIVIDER` against the minter's own index |
| **Harm** | 1000 SY mints 1200 PT onto the pool and the book records 1100. 100 PT is not in `totalSupplyPt` |
| **Chain** | local synthetic |

## TL;DR

The pool and the YT minter each store an index. A swap prices `ytOut` with the pool index and tells the minter to mint from `syOut`. The minter multiplies by its own index. If the minter was updated from 1.1 to 1.2 and the pool was not, a 1000 SY swap books 1100 PT and the minter delivers 1200 PT and 1200 YT. `balanceOf(pool) - totalSupplyPt` is 100. Those 100 PT sit on the pool outside the reserve accounting. Sending the pool index into the mint, which is the report's short-term fix, mints 1100 and the stuck amount is 0.

The window is two messages. This reproduction sets the minter index and leaves the pool index, then swaps, in one transaction. Nothing here depends on `warp`.

## The vulnerable code

```solidity
uint256 syOut = syIn;
// @> VULN: ytOut uses the pool index, which can lag the minter index
ytOut = syOut * poolIndex / DIVIDER;
totalSupplyPt += ytOut;
lastMinted = minter.mint(syOut, msg.sender, address(this));
```

The minter then does `minted = syAmount * index / DIVIDER` with `index` equal to 1.2, not 1.1.

## Diagrams

```mermaid
flowchart TD
    A["Minter index moves to 1.2"] --> B["Pool index is still 1.1"]
    B --> C["User swaps 1000 SY"]
    C --> D["Pool books ytOut of 1100 PT"]
    D --> E["Minter mints 1200 PT and 1200 YT"]
    E --> F["Pool PT balance is 1200"]
    F --> G["100 PT is outside totalSupplyPt"]
```

## Fix

**Send the pool's index with the mint and have the minter mint at it.** `swapSyForYt` now calls
`minter.mintAt(syOut, poolIndex, ...)` instead of `minter.mint(syOut, ...)`, so the minter prices
the mint with the index the pool used for `ytOut`. The PoC's `YTMinter` already has that
index-taking `mintAt`; it is unchanged, and so are the storage layout and the interface. This is
the fix FIVA shipped for this finding (PR #155 and PR #170, per Trail of Bits' fix review).

```diff
     function swapSyForYt(uint256 syIn) external returns (uint256 ytOut) {
         uint256 syOut = syIn;
         ytOut = syOut * poolIndex / DIVIDER;
-        // @> VULN: ytOut uses the pool index, which can lag the minter index
+        // FIX: the mint below is priced with this same pool index, not the minter's own
         sy.transferFrom(msg.sender, address(this), syIn);
         totalSupplySy += syIn;
         totalSupplyPt += ytOut;
         ptLocked += ytOut;
-        lastMinted = minter.mint(syOut, msg.sender, address(this));
+        lastMinted = minter.mintAt(syOut, poolIndex, msg.sender, address(this)); // FIX: send the pool index to the minter
     }
```

**Why it stops the exploit.** The loss needs the minter to mint with a different index than the
one the pool booked. The race window is still there (minter index 1.2, pool index 1.1), but the
1000 SY swap now mints 1000 * 1.1 = 1100 PT to the pool and 1100 YT to the user, the same 1100
the pool added to `totalSupplyPt`. The pool holds 1100 PT against 1100 booked, so 0 PT is stuck
(was 1200 held, 100 stuck), and `ptLocked` returns to 0.

**Provenance.** Trail of Bits' [fix review](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-FIVA-yieldtokenizationprotocol-securityreview.pdf)
(Appendix D) marks TOB-FIVA-13 resolved in PR #155 and PR #170: the Pool sends its
`storage::index` with the messages to the YTMinter, and the YTMinter uses that index instead of
its stored one to mint and redeem. This is the report's short-term recommendation. The FIVA PRs
are not public, so the patch applies the described change to this PoC's Solidity model of the
FunC handlers. The report also mentions the YT-to-SY redeem direction; this PoC models only the
SY-to-YT swap. The fix review notes that a swapper can still get a slightly better price in the
window when the two indexes differ, and rates that as limited because the index moves by a small
amount per update.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss.sol](patch/src/test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss.sol);
[test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss_patch.sol](test/57093-race-condition-in-yt-swap-and-index-update-can-lead-to-loss_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sticks_100_pt` (control, original code) | PASS: 1100 booked, 1200 minted, 100 PT stuck, user got 1200 YT |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: minter index 1.2, pool index 1.1; 1100 booked, 1100 minted, 0 PT stuck, `ptLocked` 0 |
| `test_patched_swapMintsBookedAmount` (functionality) | PASS: two honest swaps (1000 and 500 SY at 1.1) give 1650 YT, 1650 PT on the pool, book 1650 |
| `test_patched_minterIndexLowerStillMatchesBook` (functionality) | PASS: minter index 1.0 below the pool's 1.1; 1100 minted, pool PT equals the book |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the `mintAt` call that passes the
pool's index to the minter.
