# CosmicSignatureGame — a bid off an expired round deadline only nudges it one increment, so the main prize is claimable in the same transaction

> **Vulnerability classes:** vuln/logic/stale-deadline · vuln/logic/missing-upper-bound-check · vuln/access-control/unprotected-function
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Arbitrum One at block 534,012,454 and `[PASS] testExploit` plus `[PASS] testControl_SmallOvershootClaimReverts`.

---

## Key info

| | |
|---|---|
| **Loss** | **12.387355321356632906 ETH** net (the attacker took the **13.982973931727342145 ETH** main prize and paid one **1.595618610370709239 ETH** bid). The seedless Playground nets the same 12.387355 ETH. |
| **Vulnerable contract** | CosmicSignatureGame proxy [`0x6a714Ae7B5b6eA520F6BCA23d2E609C4Fd5863F2`](https://arbiscan.io/address/0x6a714Ae7B5b6eA520F6BCA23d2E609C4Fd5863F2) (impl CosmicSignatureGameV3 [`0xc1b97E1b0baC86248653B18706dbC5c8898c5c06`](https://arbiscan.io/address/0xc1b97E1b0baC86248653B18706dbC5c8898c5c06#code)) |
| **Victim** | The game's ETH prize pool (68.32 ETH at the fork block) and the honest last bidder who should have won the round |
| **Attacker** | EOA [`0x194ed91aF11A0884bcd0ae8B66bF75572726f7FC`](https://arbiscan.io/address/0x194ed91aF11A0884bcd0ae8B66bF75572726f7FC) via attack contract [`0xe89bFcdE839b8DB3dA7A9a637cc78f3a0ad93C59`](https://arbiscan.io/address/0xe89bFcdE839b8DB3dA7A9a637cc78f3a0ad93C59) |
| **Attack tx** | [`0x4316456f1cd6a3ec9cc52c7360f9d7641ef55f15debaf07774498da975529f28`](https://arbiscan.io/tx/0x4316456f1cd6a3ec9cc52c7360f9d7641ef55f15debaf07774498da975529f28) |
| **Chain / block / date** | Arbitrum One / fork block **534,012,454** (one block before the attack tx) / 2026-12-17 |

## TL;DR

CosmicSignatureGame is a last-bidder game. Each ETH bid is supposed to keep the round alive by pushing a deadline (`mainPrizeTime`) forward, and once that deadline passes the last bidder may call `claimMainPrize()` to take a percentage of the whole contract balance as the main ETH prize. In `CosmicSignatureGameV3` the deadline extension is **additive off the stored value and never rebased to now**:

```solidity
mainPrizeTime += getMainPrizeTimeIncrement();   // one increment, no max(mainPrizeTime, block.timestamp)
```

At the fork block the round's deadline had already elapsed by **3862 seconds** while one increment is only **3709 seconds**, and nobody had claimed. The attacker places a single ordinary bid: that makes it the last bidder, but the bid adds just one 3709-second increment to the stale `mainPrizeTime`, which leaves the deadline **153 seconds still in the past**. `claimMainPrize()`'s gate only checks the lower bound — `if (!(block.timestamp >= mainPrizeTime)) revert MainPrizeEarlyClaim(...)` — with no upper bound and nothing that invalidates a stale deadline, so the fresh last bidder claims the full main prize in the same transaction. `bidWithEth` and `claimMainPrize` are both public and unguarded.

Reproduction: one bid of 1.595618 ETH takes the 13.982973 ETH main prize, netting **12.387355 ETH**, matching the reported ~12.39 ETH loss. The negative control runs the identical bid-then-claim sequence from a state whose deadline is stale by *less* than one increment; there the single bid pushes the deadline into the future and `claimMainPrize()` reverts, so the attacker only loses the bid — isolating the stale-by-more-than-one-increment condition as the entire cause.

## The call

`MainPrizeCommonV2._extendMainPrizeTime`, called from `_bidCommon` on every bid after the first of a round:

```solidity
function _extendMainPrizeTime() internal {
    unchecked {
        uint256 mainPrizeTimeIncrement_ = getMainPrizeTimeIncrement();
        mainPrizeTime += mainPrizeTimeIncrement_;    // @> additive off a possibly-stale value, not rebased to block.timestamp
    }
}
```

Because the extension never clamps `mainPrizeTime` up to `block.timestamp` first, a bid placed when the deadline is already further in the past than one increment lands a deadline that is *still* in the past. The claim gate then passes immediately.

## Diagram

```mermaid
flowchart TD
    A[Round deadline already expired by more than one increment] --> B[Attacker bids once and becomes last bidder]
    B --> C[mainPrizeTime plus one increment is still in the past]
    C --> D[claimMainPrize gate checks only the lower bound]
    D --> E[Attacker takes the 13.98 ETH main prize in the same tx]
```

## Fix

**Add the bid's time increment to the later of `mainPrizeTime` and `block.timestamp`.** `_extendMainPrizeTime()` now starts the increment at `Math.max(mainPrizeTime, block.timestamp)`. A bid placed while the round is live extends the deadline exactly as before; a bid placed after the deadline sets it one full increment after now. The storage layout and the external interface do not change. This is the fix the project committed for V4 two days after the incident ([commit 4fa55eb7](https://github.com/PredictionExplorer/Cosmic-Signature/commit/4fa55eb7146441724f54a4dd84d3dfa01ab2f175)), applied here to the deployed V3 source.

```diff
 // SPDX-License-Identifier: CC0-1.0
 pragma solidity =0.8.34;
 
+import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
 import { CosmicSignatureConstants } from "./libraries/CosmicSignatureConstants.sol";

 	function _extendMainPrizeTime() internal {
 		// #enable_smtchecker /*
 		unchecked
 		// #enable_smtchecker */
 		{
 			// Comment-202606175 applies.
+			// If the deadline has passed, start the increment at the current block timestamp.
+			// This prevents a bidder from bidding and claiming the main prize in one transaction.
+			uint256 mainPrizeCorrectedTime_ = Math.max(mainPrizeTime, block.timestamp);
 			uint256 mainPrizeTimeIncrement_ = getMainPrizeTimeIncrement();
-			mainPrizeTime += mainPrizeTimeIncrement_;
+			mainPrizeTime = mainPrizeCorrectedTime_ + mainPrizeTimeIncrement_;
 		}
 	}
```

**Why it stops the exploit.** The attack needs the deadline to still be in the past right after the attacker's own bid. At the fork block the deadline was 3862 seconds old and one increment is 3709 seconds, so the original code left it 153 seconds in the past. With the fix the same bid sets `mainPrizeTime` to `block.timestamp + 3709`. `claimMainPrize()` then fails its `block.timestamp >= mainPrizeTime` check and reverts with `MainPrizeEarlyClaim`, and because the bid and the claim are one transaction the revert undoes the bid as well. The attacker ends with the 1.595618610370709239 ETH it started with, and the game keeps its 68.319251048266001490 ETH.

**Provenance.** The code lines are the project's own: [PredictionExplorer/Cosmic-Signature commit 4fa55eb7](https://github.com/PredictionExplorer/Cosmic-Signature/commit/4fa55eb7146441724f54a4dd84d3dfa01ab2f175) ("Give late bids a full main prize time increment in V4", 2026-12-19) makes this change in V4's `MainPrizeCommon.sol`, and its V4 change notes describe the result as "like in V1". We apply the same three code lines and two of its comment lines to the deployed V3 file `contracts/production/MainPrizeCommonV2.sol`; the commit's documentation, test and fuzz-model changes are not part of the patch. The lines that commit removes show the behaviour was already described in the source: the old comment said that if `mainPrizeTime` does not end up in the future, the new last bidder can bid and claim within one transaction. The commit also records a trade-off of the fix: every bid now postpones the time at which anybody may claim, so an unchallenged bidder can keep prolonging a round. When this section was written (2026-12-30), Arbiscan still listed the V3 implementation behind the proxy, so the fix was in the repository and not yet deployed. The incident was flagged by [SlowMist](https://x.com/SlowMist_Team/status/2133411401456853314).

**Verified with Foundry.** The patched source ([patch/src/contracts/production/MainPrizeCommonV2.sol](patch/src/contracts/production/MainPrizeCommonV2.sol)) is compiled into `CosmicSignatureGameV3` with the on-chain implementation's exact compiler settings (solc 0.8.34, via-IR; the original source reproduces the deployed bytecode) and etched over the implementation `0xc1b97E1b0baC86248653B18706dbC5c8898c5c06` at the fork block ([patch/runtime/](patch/runtime/0xc1b97e1b0bac86248653b18706dbc5c8898c5c06.hex)). [test/CosmicSignatureGame_patch.sol](test/CosmicSignatureGame_patch.sol) runs the Playground exploit ([test/2026-12-CosmicSignatureGame.sol](test/2026-12-CosmicSignatureGame.sol)) against both versions. From the registry root:

```bash
_shared/run_poc.sh 2026-12-CosmicSignatureGame_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_bidThenClaimTakesMainPrize` (control, original code) | PASS: after the bid the deadline is still 153 seconds in the past; the attacker takes the 13.982973931727342145 ETH main prize for a 1.595618610370709239 ETH bid, net 12.387355321356632906 ETH; game ETH 68.319251048266001490 → 34.957434829318355369 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `MainPrizeEarlyClaim(block.timestamp + 3709, block.timestamp)`; the attacker still holds only its 1.595618610370709239 ETH, the game still holds 68.319251048266001490 ETH, and the last bidder, deadline and round number are unchanged |
| `test_patched_lateBidThenOnTimeClaimPaysTheLastBidder` (functionality) | PASS: an honest late bid sets the deadline to now + 3709 seconds; a claim one second early reverts; at the deadline the last bidder is paid the 13.982973931727342145 ETH main prize and the next round begins |
| `test_patched_liveRoundBidExtendsDeadlineByOneIncrement` (functionality) | PASS: a second bid 600 seconds later, while the round is live, moves the deadline by exactly 3709 seconds, as before the fix |

The two tests of the original suite (`testExploit`, `testControl_SmallOvershootClaimReverts`) still pass.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the `Math.max(mainPrizeTime, block.timestamp)` line in `_extendMainPrizeTime()`, where the bid's increment now starts at the current time.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-CosmicSignatureGame_exp -vv
```

`testExploit` asserts the attacker nets positive ETH (measured 12.387355321356632906, `assertGe(netProfit, 12 ether)`). `testControl_SmallOvershootClaimReverts` runs the same bid-then-claim from a state stale by less than one increment and asserts the claim reverts, isolating the stale-deadline overshoot as the sole source of profit.
