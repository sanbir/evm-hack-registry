# Alchemix: A veALCX holder calls poke() 3x within one epoch (poke lacks the onlyNewEpoch guard that v

> **Vulnerability classes:** vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38189-lack-of-access-control-in-poke-function-allows-in-unlimited.md -->

## Root cause

A veALCX holder calls poke() 3x within one epoch (poke lacks the onlyNewEpoch guard that vote()/reset() have), re-accruing FLUX each call so unclaimedFlux reaches 3x the legitimate per-epoch entitlement — 2e18 excess FLUX over-minted to the attacker.

```solidity
        // Previous boost will be taken into account with weights being pulled from the votes mapping
        uint256 _boost = 0;

        if (msg.sender != admin) {
            require(IVotingEscrow(veALCX).isApprovedOrOwner(msg.sender, _tokenId), "not approved or owner");
        }
```

## Why it's exploitable here

A veALCX holder calls poke() 3x within one epoch (poke lacks the onlyNewEpoch guard that vote()/reset() have), re-accruing FLUX each call so unclaimedFlux reaches 3x the legitimate per-epoch entitlement — 2e18 excess FLUX over-minted to the attacker.

## Attack path

```mermaid
flowchart TD
  S0["Once-per-epoch guard vote() has"]
  S1["poke's only gate is admin check"]
  S2["Loop over the token's pools"]
  S3["Copy existing per-pool votes"]
  S4["Funnel into internal _vote"]
  H["A veALCX holder calls poke() 3x within one epoch (poke lacks the onlyN"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L138** — Once-per-epoch guard vote() has: `vote()` enforces one action per epoch via this `lastVoted` check — the exact guard `poke()` is missing, which is the whole bug.
2. **L155** — poke's only gate is admin check: Root cause: `poke()`'s sole check is `msg.sender != admin`, with no per-epoch guard, so any holder can re-poke repeatedly within one epoch.
3. **L163** — Loop over the token's pools: poke iterates the token's pools to rebuild its current vote weights before re-casting them.
4. **L164** — Copy existing per-pool votes: Each pool's prior weight is read from `votes[_tokenId]`, so poke replays the same vote and re-triggers FLUX accrual every call.
5. **L170** — Funnel into internal _vote: poke calls `_vote`, the shared routine that accrues FLUX — with no epoch check, each poke re-runs it and re-accrues.
6. **L176** — Stamp lastVoted timestamp: `_vote` updates `lastVoted`, but because poke never reads it, this stamp never stops the repeated accrual.
7. **L185** — Epoch length is two weeks: `DURATION` defines the 2-week epoch that the missing guard was meant to bound FLUX accrual to.

## Fix

**Add the onlyNewEpoch guard to poke().** `poke()` is declared with the same
`onlyNewEpoch(_tokenId)` modifier that `vote()` and `reset()` already carry. Its body is unchanged:
it still checks the caller, copies the token's stored votes and calls `_vote()`, which accrues FLUX.
No state variable, storage slot or function signature changes.

```diff
-    function poke(uint256 _tokenId) public { // @> BUG: missing onlyNewEpoch guard (vote()/reset() have it) -> re-accrues FLUX on every call within one epoch
+    function poke(uint256 _tokenId) public onlyNewEpoch(_tokenId) { // FIX: same once-per-epoch guard as vote()/reset() -> FLUX accrues at most once per epoch
         // Previous boost will be taken into account with weights being pulled from the votes mapping
         uint256 _boost = 0;
```

**Why it stops the exploit.** Every `poke()` reaches `FluxToken.accrueFlux()`, which adds one epoch of
`claimableFlux` to `unclaimedFlux`. With the guard, `poke()` must first find the current epoch start,
`(block.timestamp / DURATION) * DURATION`, later than `lastVoted[_tokenId]`, and `_vote()` stamps
`lastVoted` on every successful call. So the first poke in an epoch accrues 1e18 FLUX and any second
poke in that epoch reverts with `TOKEN_ALREADY_VOTED_THIS_EPOCH`. The PoC's `run()` makes three
pokes in one transaction, so it reverts as a whole: `unclaimedFlux` stays 0 and the attacker gets
0 OVERMINT-FLUX instead of 2e18. (The replay runs at `block.timestamp` 1, which is inside epoch 0,
so there the first poke already fails the check, as `vote()` would; at a later timestamp the
second poke is the one that reverts, which the forge test checks.)

**Provenance.** No Alchemix fix was found: `src/Voter.sol` on the `main` branch of
[alchemix-v2-dao](https://github.com/alchemix-finance/alchemix-v2-dao) (last push 2024-04-29, before
the May 2024 Immunefi Boost) still declares `poke()` without the guard. This finding's own report
suggests a `hasPoked` flag that skips FLUX accrual during `poke()`. Duplicate reports of the same bug
recommend adding the existing `onlyNewEpoch` modifier to `poke()`
([Immunefi #31196](https://reports.immunefi.com/alchemix/31196-sc-critical-voterpoke-does-not-check-lastvoted-resulting-in...)),
and the patch follows that: it reuses the protocol's own once-per-epoch guard, needs no new state,
and keeps `poke()` accruing the one legitimate epoch of FLUX instead of none. A side effect: a token
that already voted or poked in the current epoch cannot be poked again until the next epoch, the
same restriction `vote()` has.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited.sol](patch/src/test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited.sol);
[test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited_patch.sol](test/38189-lack-of-access-control-in-poke-function-allows-in-unlimited_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pokeReAccruesFluxWithinOneEpoch` (control, original code) | PASS: 3 pokes in one epoch, `unclaimedFlux` 3e18 for a 1e18 entitlement, 2e18 OVERMINT-FLUX at the attacker |
| `test_patched_exploitBlocked` (same attack, patched code, timestamp 1) | PASS: `run()` reverts with `TOKEN_ALREADY_VOTED_THIS_EPOCH`; 0 FLUX credited, 0 over-mint, no marker minted |
| `test_patched_exploitBlockedMidEpoch` (same attack in the middle of epoch 10) | PASS: `run()` reverts with `TOKEN_ALREADY_VOTED_THIS_EPOCH`; 0 over-mint |
| `test_patched_repeatPokeInEpochReverts` | PASS: first poke accrues 1e18, the repeat in the same epoch reverts, `unclaimedFlux` stays 1e18 |
| `test_patched_pokeAccruesOncePerEpoch` (functionality) | PASS: owner poke, admin poke and `vote()` in three consecutive epochs accrue 1e18 each (3e18 total); a stranger's poke is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `onlyNewEpoch` check that the first
`poke()` now fails.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 38189-lack-of-access-control-in-poke-function-allows-in-unlimited_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A veALCX holder calls poke() 3x within one epoch (poke lacks the onlyNewEpoch guard that vote()/reset() have), re-accruing FLUX each call so**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
