# Zero Staking: reentrancy in `stake()` re-credits a stale reward timestamp to drain the reward pool

> **Vulnerability classes:** `reentrancy-single-function`, `stale-timestamp-accounting`, `reward-theft`
>
> **Reproduction:** A faithful minimal reproduction. The vulnerable `stake()` / `_checkRewards()` ordering is reproduced VERBATIM (marked `@>`), with the reward token, the ERC721 receipt-mint callback, and a settable clock as minimal doubles. Local deploy, no fork, no cheatcodes.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59357-malicious-user-can-drain-rewards-through-reentrancy-in-staki.md -->

## Root cause

`StakingERC721.stake()` accrues pending rewards from the elapsed window `(now - staker.lastUpdatedTimestamp)`, but only writes `staker.lastUpdatedTimestamp` at the **very end** of the call. In between, it calls `_safeMint()`, which invokes `onERC721Received()` on the recipient. A malicious contract staker re-enters `stake()` during that callback: because `lastUpdatedTimestamp` is still the **stale** pre-call value, `_checkRewards()` credits the *same* elapsed window again on every reentry.

```solidity
function _checkRewards(Staker storage staker) internal view returns (uint256) {
    return ((currentTime - staker.lastUpdatedTimestamp) * REWARDS_PER_SEC * staker.amountStaked) / 1e18; // @> uses STALE lastUpdatedTimestamp — re-credited on every reentry
}

function stake(uint256 amount) external {
    Staker storage staker = stakers[msg.sender];

    staker.owedRewards += _checkRewards(staker); // @> accrue against the not-yet-updated timestamp
    staker.amountStaked += amount;

    _safeMint(msg.sender, nextTokenId++); // @> external onERC721Received callback fires BEFORE the timestamp is updated

    staker.lastUpdatedTimestamp = currentTime; // @> lastUpdatedTimestamp written only at the END of stake()
}
```

The state update that would close the accrual window happens *after* the untrusted external call instead of before it — a checks-effects-interactions violation on the reward accounting. The same risk exists in `StakingERC20.stake()` when ERC777 tokens (with `tokensReceived` hooks) are accepted.

## Why it's exploitable here

- **Attacker-controlled callback:** the staker is a contract implementing `onERC721Received`, so it fully controls the reentrant call that fires mid-`stake()`.
- **No guard:** neither `stake()` nor `unstake()` carries a `nonReentrant` modifier, and the timestamp is not finalized before the mint, so nothing blocks re-entry into the same accrual window.
- **Who funds the loss:** the inflated `owedRewards` is paid out in real reward tokens from the staking contract's **shared reward pool** — the excess comes directly out of other honest stakers' rewards.
- **Systemic reach:** the depth of reentry is attacker-chosen, so pending rewards inflate to an arbitrary multiple of the honest amount; the same pattern applies to the ERC20/ERC777 staking path.

## Attack path

```mermaid
flowchart TD
    A["Attacker stakes 1 token; 1000s of rewards accrue"] --> B["Attacker calls exploitStake, arming reentry"]
    B --> C["stake(0): owedRewards += stale-window rewards"]
    C --> D["_safeMint calls onERC721Received before lastUpdatedTimestamp is written"]
    D --> E["Receiver re-enters stake(0): stale timestamp re-credits the same 1000s window"]
    E --> C
    E --> F["After 4 reentries, claim() transfers 5000 RWD, 5x fair, from the shared pool"]
```

## Marked-line walkthrough (Playground)

1. **Line 97** — `staker.owedRewards += _checkRewards(staker)` credits pending rewards using the still-stale `lastUpdatedTimestamp`, before `_safeMint` hands control to the attacker's receiver.
2. **Line 102** — `staker.lastUpdatedTimestamp = currentTime` runs only at the end of `stake()`, *after* `_safeMint` (line 100), so during the `onERC721Received` callback the timestamp is still stale and the reentry window stays open.
3. **Line 91 (VULN)** — `_checkRewards` multiplies `(currentTime - stale lastUpdatedTimestamp)` by the stake; re-entered during the mint callback it re-credits the same window every time, inflating pending rewards to 5x the honest amount.

## PoC

```bash
cd 59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta_exp
forge test -vv
```

The exploit stakes 1 token, advances 1000 seconds (honest accrual = 1,000 RWD), then re-enters `stake(0)` four times during the mint callback and claims **5,000 RWD** (5x fair, 4,000 RWD stolen from the shared pool); the fixed-variant control that finalizes the timestamp before `_safeMint` sees a zero elapsed window on each reentry and claims exactly the fair 1,000 RWD. Served at `/hacks/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta/`.

## Remediation

Finalize `lastUpdatedTimestamp` **before** any external call, so a reentrant `stake()` sees a zero elapsed window and accrues nothing:

```diff
 function stake(uint256 amount) external {
     Staker storage staker = stakers[msg.sender];

     staker.owedRewards += _checkRewards(staker);
     staker.amountStaked += amount;
+    staker.lastUpdatedTimestamp = currentTime; // finalize timestamp BEFORE the external callback

-    _safeMint(msg.sender, nextTokenId++);
-
-    staker.lastUpdatedTimestamp = currentTime;
+    _safeMint(msg.sender, nextTokenId++);
 }
```

Equivalently, add OpenZeppelin's `nonReentrant` modifier to `stake()` and `unstake()` (and mirror the fix in the ERC20/ERC777 staking path). Reordering the state write is preferred as defense-in-depth even with a guard in place.

## Fix

**Put a reentrancy guard on stake() and claim().** `stake()` and `claim()` share a `nonReentrant` modifier: an inlined copy
of OpenZeppelin 5's `ReentrancyGuard` (same `ReentrancyGuardReentrantCall()` error, same 1/2
status values) whose status slot is appended after `stakers`, so the existing storage layout and
the external interface are unchanged. The guard on `stake()` is the fix Zero shipped
([zModules commit 0a9a94b](https://github.com/zer0-os/zModules/commit/0a9a94bb49ec54fce5e6bd8859be3f981fbbac4a),
"ZS-1 remove reentrancy for stake() and unstake() on both contracts"); the guard on `claim()` is
an addition in this model (see Provenance).

```diff
-    function stake(uint256 amount) external {
+    function stake(uint256 amount) external nonReentrant {
         Staker storage staker = stakers[msg.sender];
 
         staker.owedRewards += _checkRewards(staker); // @> accrue against the not-yet-updated timestamp
```

```diff
-    function claim() external {
+    function claim() external nonReentrant {
         Staker storage staker = stakers[msg.sender];
```

```diff
         rewardToken.transfer(msg.sender, amount);
     }
 
+    // FIX: OpenZeppelin ReentrancyGuard (v5) on stake() and claim(). Zero guarded stake()/unstake().
+    error ReentrancyGuardReentrantCall();
+    uint256 private constant NOT_ENTERED = 1;
+    uint256 private constant ENTERED = 2;
+    uint256 private _status; // new slot appended after `stakers`: existing layout unchanged
+
+    modifier nonReentrant() {
+        if (_status == ENTERED) revert ReentrancyGuardReentrantCall(); // FIX: a re-entered stake() reverts
+        _status = ENTERED;
+        _;
+        _status = NOT_ENTERED;
+    }
+
```

**Why it stops the exploit.** The theft needs `stake(0)` to run again from inside
`onERC721Received`, while the outer `stake(0)` has not yet written `lastUpdatedTimestamp`. With the
guard, the outer call holds the status at `ENTERED` across `_safeMint`, so the first re-entered
`stake(0)` reverts with `ReentrancyGuardReentrantCall()` before `_checkRewards` runs. The revert
unwinds the callback, the mint and the outer stake, so the PoC's `run()` reverts as a whole and the
pool keeps all 1,000,000 RWD. Replaying the same calls step by step, the attacker's `owedRewards`
stays 0 after the blocked cascade and a later `claim()` pays the fair 1,000 RWD instead of 5,000. A `claim()` from that same callback hits the same guard and reverts before `_checkRewards` or any transfer runs, so nothing is paid and the pool still holds 1,000,000 RWD.

**Provenance.** Quantstamp recommended either a reentrancy guard on `stake()` and `unstake()` or
writing `lastUpdatedTimestamp` before any external call; the Remediation section above shows the
second option, but Zero shipped the first: `StakingBase` now inherits OpenZeppelin 5.0.2
`ReentrancyGuard`, and `stake()`/`unstake()` of both `StakingERC20` and `StakingERC721` are
`nonReentrant`. The PoC's `StakingERC721` has no `unstake()` and no OpenZeppelin dependency, so
the patch inlines the same guard. Commit 0a9a94b left `claim()` itself unguarded, and this model guards `claim()` because `claim()` is the payout that re-reads the stale window. The PoC's
`StakingERC721Fixed` (the timestamp-reorder variant used by the control test) is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta.sol](patch/src/test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta.sol);
[test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta_patch.sol](test/59357-malicious-user-can-drain-rewards-through-reentrancy-in-sta_patch.sol)
runs the same `Exploit` and `MaliciousStaker` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reentrancy_inflatesRewards` (control, original code) | PASS: fair 1,000 RWD, claimed 5,000 RWD, 4,000 RWD stolen |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` and `exploitStake()` revert with `ReentrancyGuardReentrantCall()`; pool keeps 1,000,000 RWD, `owedRewards` 0, later claim pays the fair 1,000 RWD; a `claim()` from `onERC721Received` also reverts and the pool still holds 1,000,000 RWD |
| `test_patched_honestStakeAndClaimWork` (functionality) | PASS: an EOA stakes twice and claims exactly 1,300 RWD; a non-reentering contract receiver stakes twice and claims 1,000 RWD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staking contract. "Go to the fix" stops on the guard check that
reverts the re-entered `stake(0)`.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59357-malicious-user-can-drain-rewards-through-reentrancy-in-staki.md
- Quantstamp report (Zero Staking): https://certificate.quantstamp.com/full/zero-staking/40ffa176-7b8d-43ec-a7e2-29732c12f21e/index.html
- Client fix commit: `0a9a94bb49ec54fce5e6bd8859be3f981fbbac4a`
