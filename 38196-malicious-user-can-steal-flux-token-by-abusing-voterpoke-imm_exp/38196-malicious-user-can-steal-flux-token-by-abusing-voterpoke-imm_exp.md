# Alchemix: A malicious veALCX holder pokes 3x in one epoch

> **Vulnerability classes:** vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm.md -->

## Root cause

A malicious veALCX holder pokes 3x in one epoch, tripling unclaimedFlux via accrueFlux's unbounded accumulation, then claimFlux mints 3 FLUX (3x the fair 1e18 single-epoch entitlement, a 2e18 illegitimate over-mint) to the attacker EOA.

```solidity
    /// @dev Verbatim audited source (see VERBATIM marker above).
    function accrueFlux(uint256 _tokenId) external {
        require(msg.sender == voter, "not voter");
        uint256 amount = IVotingEscrow(veALCX).claimableFlux(_tokenId);
        unclaimedFlux[_tokenId] += amount; // @> no claimed/per-epoch tracking: repeated pokes accumulate claimableFlux without bound
    }
```

## Why it's exploitable here

A malicious veALCX holder pokes 3x in one epoch, tripling unclaimedFlux via accrueFlux's unbounded accumulation, then claimFlux mints 3 FLUX (3x the fair 1e18 single-epoch entitlement, a 2e18 illegitimate over-mint) to the attacker EOA.

## Attack path

```mermaid
flowchart TD
  S0["Setup: token name"]
  S1["Internal FLUX mint helper"]
  S2["Setup: ERC20 helper returns true"]
  S3["Setup: wire the Voter address"]
  S4["Claim reads inflated FLUX amount"]
  H["A malicious veALCX holder pokes 3x in one epoch, tripling unclaimedFlu"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L41** — Setup: token name: Setup: constructor wiring assigns the FLUX token's `name`.
2. **L45** — Internal FLUX mint helper: Setup: `_mint` is the routine that will over-issue FLUX once the claim reads the inflated, accumulated balance.
3. **L58** — Setup: ERC20 helper returns true: Setup: standard ERC20 boilerplate returning `true` — plumbing of the FLUX token.
4. **L105** — Setup: wire the Voter address: Setup: `setVoter` links the escrow to the Voter whose unguarded `poke` drives the repeated accrual.
5. **L126** — Claim reads inflated FLUX amount: Root cause: this reads `claimableFlux`, which `accrueFlux` let accumulate with no epoch cap — after 3 pokes it returns 3x the fair amount, then minted.
6. **L132** — updateFlux adjusts accrual: `updateFlux` is part of the accrual bookkeeping the repeated pokes exploit to run `unclaimedFlux` up.
7. **L164** — unclaimedFlux accumulator storage: `unclaimedFlux` is the per-token accumulator that grows unbounded across pokes, holding the tripled claimable amount.

## Fix

**Credit a token's FLUX at most once per epoch in accrueFlux.** `accrueFlux` now records, per
token, the 2-week epoch it last credited (`fluxAccrued[tokenId][epochStart]`). A repeat call in
the same epoch returns without adding `claimableFlux` again. One constant and one mapping are
appended after `unclaimedFlux`. No existing state variable moves and the external interface is
unchanged; `updateFlux` and `claimFlux` are untouched.

```diff
     mapping(uint256 => uint256) public unclaimedFlux; // tokenId => amount of unclaimed flux
+    uint256 internal constant DURATION = 2 weeks; // FIX: epoch length, the same as Voter.DURATION
+    mapping(uint256 => mapping(uint256 => bool)) public fluxAccrued; // FIX: tokenId => epoch start => already accrued
```

```diff
     // ── VERBATIM src/FluxToken.sol L188-L192 ──
-    /// @dev Verbatim audited source (see VERBATIM marker above).
+    /// @dev Patched: a token's claimableFlux is credited at most once per epoch.
     function accrueFlux(uint256 _tokenId) external {
         require(msg.sender == voter, "not voter");
+        uint256 epochStart = (block.timestamp / DURATION) * DURATION; // FIX: current epoch, computed as Voter.onlyNewEpoch does
+        if (fluxAccrued[_tokenId][epochStart]) return; // FIX: this epoch's flux was already credited, a repeat poke adds nothing
+        fluxAccrued[_tokenId][epochStart] = true;
         uint256 amount = IVotingEscrow(veALCX).claimableFlux(_tokenId);
-        unclaimedFlux[_tokenId] += amount; // @> no claimed/per-epoch tracking: repeated pokes accumulate claimableFlux without bound
+        unclaimedFlux[_tokenId] += amount;
     }
```

**Why it stops the exploit.** The attack pokes three times in one epoch so that `accrueFlux` adds
the same 1 FLUX entitlement (2 ether of voting power at 50%) three times. With the fix, the first
poke credits 1 FLUX and marks the epoch; the second and third find the mark and return before
reading `claimableFlux`. `unclaimedFlux` stays at 1 FLUX, `claimFlux` mints only that 1 FLUX, and
the exploit's own check `require(attackerMinted > fairSingleEpoch, "no over-mint occurred")`
reverts, rolling the whole run back: 0 FLUX minted instead of 3.

**Provenance.** Derived. The finding (Immunefi Alchemix Boost report
[#31386](https://reports.immunefi.com/alchemix/31386-sc-critical-malicious-user-can-steal-flux-token-by-abusing-...),
AuditVault 38196) gives no recommended mitigation and no protocol response, and the
[alchemix-v2-dao](https://github.com/alchemix-finance/alchemix-v2-dao/commits/main) repository has
no commit after the audited `f1007439` (2024-04-29), so there is no shipped fix to adopt. Other
Boost reports on the same bug propose putting `Voter`'s `onlyNewEpoch` check on `poke`; in this
reproduction `Voter` is a double, so the patch removes the stated root cause in `FluxToken`
instead: `accrueFlux` credits once per epoch, with the epoch computed the way `onlyNewEpoch`
computes it. A repeat call returns silently rather than reverting, so a later poke in the same epoch is a
no-op for FLUX and the transaction that triggered it still goes through. The `FluxTokenFixed` contract already in the
synthetic file (used by the PoC's control test) keys on `VotingEscrow.epoch()`, which the double
fixes at 1; the patch uses the timestamp epoch so that accrual resumes in the next 2-week epoch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm.sol](patch/src/test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm.sol);
[test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm_patch.sol](test/38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pokeInflatesUnclaimedFlux_overMintsFlux` (control, original code) | PASS: 3 pokes leave 3 FLUX unclaimed; the attacker mints 3 FLUX, 2 FLUX over the fair 1 FLUX |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no over-mint occurred`; 0 FLUX minted; the same 3 pokes outside the exploit leave 1 FLUX unclaimed and the claim mints exactly 1 FLUX |
| `test_patched_accruesOncePerEpochAndClaims` (functionality) | PASS: the first poke of an epoch credits 1 FLUX, a later poke in that epoch adds nothing, the next epoch credits again (2 FLUX); `updateFlux` spends 0.5 FLUX on a boost and the owner claims the remaining 1.5 FLUX |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the second poke, where `accrueFlux`
finds the epoch already credited and returns.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 38196-malicious-user-can-steal-flux-token-by-abusing-voterpoke-imm_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A malicious veALCX holder pokes 3x in one epoch, tripling unclaimedFlux via accrueFlux's unbounded accumulation, then claimFlux mints 3 FLUX**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
