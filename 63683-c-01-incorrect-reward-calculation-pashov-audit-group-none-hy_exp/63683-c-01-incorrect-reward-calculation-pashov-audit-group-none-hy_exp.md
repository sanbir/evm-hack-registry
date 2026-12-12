# HYBUX: A user unstaking through the router forfeits their entire accrued reward (1000 HYBUX): _un

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy.md -->

## Root cause

A user unstaking through the router forfeits their entire accrued reward (1000 HYBUX): _unstakeNFTs claims for msg.sender (the router, which holds no position) then wipes the user's accrual, so the reward is never paid and becomes permanently unrecoverable.

```solidity
    }

    function _unstakeNFTs(address _sender, uint256[] calldata _tokenIds) internal {
        claimRewards(); // @> pays _claimRewards(msg.sender)=router, not the delegated _sender; user's accrued reward is then wiped below
        // clear the user's position and reward checkpoint, and return the NFTs
        rewards[_sender] = 0;
```

## Why it's exploitable here

A user unstaking through the router forfeits their entire accrued reward (1000 HYBUX): _unstakeNFTs claims for msg.sender (the router, which holds no position) then wipes the user's accrual, so the reward is never paid and becomes permanently unrecoverable.

## Attack path

```mermaid
flowchart TD
  S0["Public claimRewards entry point"]
  S1["Claim is credited to msg.sender"]
  S2["Unstake knows the real owner"]
  S3["Claim ignores _sender, uses caller"]
  S4["Correct claim-by-address helper"]
  H["A user unstaking through the router forfeits their entire accrued rewa"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L113** — Public claimRewards entry point: Setup: `claimRewards()` is the public claim function, but it always credits `msg.sender`, ignoring who actually owns the staked position.
2. **L114** — Claim is credited to msg.sender: `_claimRewards(msg.sender)` pays the immediate caller — fine for a direct user, but wrong when a router forwards the call for someone else.
3. **L117** — Unstake knows the real owner: `_unstakeNFTs` receives `_sender`, the true position owner, and should settle rewards to that address before removing the stake.
4. **L118** — Claim ignores _sender, uses caller: Root cause: `claimRewards()` credits `msg.sender` (the router, no position) instead of `_claimRewards(_sender)`, so the user's reward is never paid.
5. **L128** — Correct claim-by-address helper: `_claimRewards(address)` is the version that pays a named owner — the one unstake should have called, passing `_sender`.
6. **L140** — Staking contract definition: Setup: the `NFTStakingFixed` staking contract that holds positions and accrues per-user rewards.
7. **L154** — Wire up the router address: Setup: stores the router address; the router forwards user unstakes, which is exactly how `msg.sender` diverges from the real owner.

## Fix

**Claim the unstaking user's rewards, not the caller's.** `_unstakeNFTs` now calls
`_claimRewards(_sender)` instead of `claimRewards()`, so the reward is settled for the position
owner that `unstakeNFTsRouter` passes in, not for `msg.sender`. That one call is the only change:
storage layout, the external interface and the public `claimRewards()` (which still pays its
caller) are untouched.

```diff
     function _unstakeNFTs(address _sender, uint256[] calldata _tokenIds) internal {
-        claimRewards(); // @> pays _claimRewards(msg.sender)=router, not the delegated _sender; user's accrued reward is then wiped below
+        _claimRewards(_sender); // FIX: pay the position owner `_sender`, not msg.sender (the router when unstaking through it)
         // clear the user's position and reward checkpoint, and return the NFTs
         rewards[_sender] = 0;
         delete stakedTokens[_sender];
```

**Why it stops the exploit.** When Alice unstakes through `StakingRouter.unstakeNFTs`, the
router is `msg.sender` inside `NFTStaking`, so the old `claimRewards()` settled the router's
(empty) balance and the next line wiped Alice's 1000 HYBUX accrual. With the fix the claim uses
`_sender` (Alice): her 1000 HYBUX is transferred to her before `rewards[_sender] = 0` runs, and
her NFT is returned as before. The PoC's `run()` requires that Alice received nothing, so on the
patched code it reverts with `alice unexpectedly paid` and no forfeiture is recorded at the sink.

**Provenance.** This is Pashov Audit Group's recommendation for HYBUX [C-01]
([report](https://github.com/pashov/audits/blob/master/team/md/HYBUX-security-review_2025-11-11.md)):
change `claimRewards();` in `_unstakeNFTs` to `_claimRewards(_sender);`. The report marks the
finding Resolved and names a fixes-review commit (`3834eff`) in `hytopiagg/hybux-staking-audit`,
but that repository is not public, so the shipped code could not be compared. The PoC's own
`NFTStakingFixed` control contract applies the same change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy.sol](patch/src/test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy.sol);
[test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy_patch.sol](test/63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_routerUnstake_forfeitsUserRewards` (control, original code) | PASS: Alice receives 0 HYBUX, her 1000 HYBUX accrual is wiped, 1000 recorded as forfeited, the pool keeps 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `alice unexpectedly paid`, nothing recorded at the sink; the same router unstake pays Alice 1000 HYBUX, the router 0, and returns her NFT |
| `test_patched_claimAndRouterUnstakeStillWork` (functionality) | PASS: a direct `claimRewards()` pays Alice 300; a router unstake pays Bob 700 and returns his NFT; a second unstake with nothing accrued returns Alice's NFT without paying twice; non-router calls still revert with `Only router` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `_claimRewards(_sender)`
call inside `_unstakeNFTs`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63683-c-01-incorrect-reward-calculation-pashov-audit-group-none-hy_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A user unstaking through the router forfeits their entire accrued reward (1000 HYBUX): _unstakeNFTs claims for msg.sender (the router, which**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
