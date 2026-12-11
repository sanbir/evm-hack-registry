# Alchemix — unauthorized minting of unlimited FLUX in 1 transaction

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/reward-calculation/unbounded-accrual · vuln/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp.sol](test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.md -->
<!-- date: 2023-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a single veALCX position can mint any multiple of its legitimate one-time FLUX accrual within one transaction, at no cost and with no time passing |
| **Protocol** | [Alchemix](https://alchemix.fi) — `alchemix-v2-dao` (Voter / FluxToken / veALCX) |
| **Vulnerable code** | `Voter.poke(uint256 _tokenId)` — missing the `onlyNewEpoch(_tokenId)` modifier |
| **Bug class** | Missing per-epoch access guard on a reward-accruing entry point |
| **Finding** | Immunefi — Alchemix DAO · #38109 · reporter **infosec_us_team** |
| **Report** | [alchemix-finance/alchemix-v2-dao — Voter.sol](https://github.com/alchemix-finance/alchemix-v2-dao/blob/main/src/Voter.sol) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.md) |
| **Status** | Bug bounty finding — reported responsibly (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is a **bug-bounty finding**, not a historical on-chain incident. The PoC keeps
`Voter.poke()`'s missing guard verbatim (the function body is exactly as deployed —
nothing is removed, because the guard was never there) and reduces `FluxToken` /
`VotingEscrow` to the minimal accrual/claim logic the bug actually depends on.

---

## TL;DR

1. A veALCX position accrues FLUX once per epoch by calling `voter.poke(tokenId)`,
   which internally calls `_vote()` → `FluxToken.accrueFlux(tokenId)`.
2. `poke()` is **missing** the `onlyNewEpoch(_tokenId)` modifier that is supposed to
   restrict this to once per epoch.
3. `accrueFlux` unconditionally does `unclaimedFlux[tokenId] += claimableFlux(tokenId)`
   on every call — it has no memory of "already accrued this epoch".
4. An attacker calls `poke(tokenId)` **4 times in a single transaction**: unclaimed
   FLUX becomes `4 ×` the legitimate one-time amount.
5. **Harm:** `claimFlux` mints the fully inflated balance as real, transferable FLUX
   — from a single position, in one transaction, with no time passing and no
   additional stake.

---

## The vulnerable code

Verbatim, `Voter.poke`:

```solidity
function poke(uint256 _tokenId) public {
    /...
    _vote(_tokenId, _poolVote, _weights, _boost);
}
```

```solidity
function _vote(uint256 _tokenId, address[] memory _poolVote, uint256[] memory _weights, uint256 _boost) internal {
    _reset(_tokenId);
    ...
    IFluxToken(FLUX).accrueFlux(_tokenId);
}
```

```solidity
function accrueFlux(uint256 _tokenId) external {
    require(msg.sender == voter, "not voter");
    uint256 amount = IVotingEscrow(veALCX).claimableFlux(_tokenId);
    unclaimedFlux[_tokenId] += amount;
}
```

`poke()` has no `onlyNewEpoch(_tokenId)` modifier (or equivalent), unlike other
epoch-gated entry points in the same contract — so nothing stops it being called any
number of times per transaction.

---

## Root cause

The protocol's reward model assumes each veALCX position accrues FLUX **at most once
per epoch**. That invariant is supposed to be enforced by an `onlyNewEpoch(_tokenId)`
guard on the public entry points that trigger accrual. `poke()` triggers accrual
(via `_vote` → `accrueFlux`) but was never given that guard, so `accrueFlux`'s
unconditional `+=` can be invoked repeatedly with no cooldown at all — not even a
single block, let alone an epoch.

## Preconditions

- A veALCX position exists with a nonzero per-epoch claimable FLUX amount (the
  normal state for any active locker).
- No other guard in the call path (`poke` → `_vote` → `accrueFlux`) checks whether
  this epoch's reward was already accrued.

## Attack walkthrough

From [output.txt](output.txt):

1. An attacker holds one veALCX position with a `1 ether` per-epoch claimable FLUX
   amount.
2. Within a **single transaction**, the attacker calls `voter.poke(tokenId)` four
   times back-to-back — no time warp, no new epoch.
3. Each call runs `accrueFlux` unconditionally: unclaimed FLUX goes
   `0 → 1 → 2 → 3 → 4 ether`.
4. **HARM:** the attacker calls `claimFlux(tokenId, 4 ether)` and mints `4 ether` of
   real FLUX — four times their legitimate one-time accrual, extracted in one
   transaction from a single position.

## Diagrams

```mermaid
flowchart TD
    A["Attacker holds 1 veALCX position -- 1 FLUX/epoch claimable"] --> B["Call voter.poke(tokenId) #1"]
    B --> C["accrueFlux: unclaimedFlux += 1 -- total 1"]
    C --> D["Call poke(tokenId) #2 (same tx, no time passed)"]
    D --> E["accrueFlux: unclaimedFlux += 1 -- total 2"]
    E --> F["Call poke(tokenId) #3 and #4"]
    F --> G["unclaimedFlux == 4 -- 4x the legitimate amount"]
    G --> H["claimFlux mints 4 FLUX to the attacker"]
```

```mermaid
sequenceDiagram
    participant Att as Attacker
    participant V as Voter
    participant F as FluxToken
    loop 4 times, same transaction
        Att->>V: poke(tokenId)
        Note over V: no onlyNewEpoch guard
        V->>F: accrueFlux(tokenId)
        Note over F: unclaimedFlux += claimableFlux -- every call
    end
    Att->>F: claimFlux(tokenId, 4 ether)
    F-->>Att: mint 4 ether FLUX #59; 4x legitimate accrual
```

## Remediation

Restore the `onlyNewEpoch(_tokenId)` modifier on `poke()`, matching the guard used by
the other reward-accruing entry points, so accrual is capped to once per epoch no
matter how many times `poke()` is called.

## Fix

**Gate poke() with onlyNewEpoch so FLUX accrues once per epoch.** `poke()` gets the
`onlyNewEpoch(_tokenId)` modifier from Alchemix's own `Voter.sol`, and `_vote()` records
`lastVoted[_tokenId] = block.timestamp` as the real `Voter._vote` does. The PoC's reduced
`Voter` had neither, so the patch adds the `DURATION` constant (2 weeks, as in `Voter.sol`) and
the `lastVoted` mapping after its only state variable. `FluxToken`, `VotingEscrow` and the
`Exploit` are unchanged; the only new external function is the public `lastVoted` getter.

```diff
 contract Voter {
     FluxToken public flux;
+    uint256 internal constant DURATION = 2 weeks; // FIX: epoch length, as in Voter.sol
+    mapping(uint256 => uint256) public lastVoted; // FIX: when each token last accrued
 
     constructor(FluxToken _flux) {
         flux = _flux;
     }
 
-    // @> VULN: missing `onlyNewEpoch(_tokenId)` — nothing stops this being
-    //          called any number of times within a single transaction.
-    function poke(uint256 _tokenId) public {
+    // FIX: Voter.sol's own modifier, verbatim: one accrual per token per epoch.
+    modifier onlyNewEpoch(uint256 _tokenId) {
+        // Ensure new epoch since last vote
+        require((block.timestamp / DURATION) * DURATION > lastVoted[_tokenId], "TOKEN_ALREADY_VOTED_THIS_EPOCH");
+        _;
+    }
+
+    function poke(uint256 _tokenId) public onlyNewEpoch(_tokenId) {
         _vote(_tokenId);
     }
-    // FIX: function poke(uint256 _tokenId) public onlyNewEpoch(_tokenId) { _vote(_tokenId); }
 
     function _vote(uint256 _tokenId) internal {
         flux.accrueFlux(_tokenId);
+        lastVoted[_tokenId] = block.timestamp; // FIX: as Voter._vote does
     }
 }
```

**Why it stops the exploit.** The attack needs several `poke()` calls for one token in the
same epoch. The first call passes the check (`lastVoted` is 0), accrues 1 FLUX and stores the
block timestamp in `lastVoted`. The second call, in the same transaction, finds that the
current epoch did not start after `lastVoted` and reverts with
`TOKEN_ALREADY_VOTED_THIS_EPOCH`. The revert unwinds `run()`, including the first accrual: the
attacker accrues and mints 0 FLUX instead of 4. A position can still poke once per epoch and
claim that epoch's FLUX.

**Provenance.** The report ([Immunefi #30634](https://reports.immunefi.com/alchemix/30634-sc-critical-unauthorized-minting-of-unlimited-flux-in-tran...),
Alchemix Boost, May 2024) names the missing `onlyNewEpoch(_tokenId)` modifier on `poke()` as the
root cause. A duplicate report on the same bug ([#31196](https://reports.immunefi.com/alchemix/31196-sc-critical-voterpoke-does-not-check-lastvoted-resulting-in...))
proposes exactly `function poke(uint256 _tokenId) public onlyNewEpoch(_tokenId)`. No public fix
commit exists: the `main` branch of
[alchemix-v2-dao](https://github.com/alchemix-finance/alchemix-v2-dao/blob/main/src/Voter.sol)
(last push 2024-04-29, before the Boost) and its other branches still have an unguarded
`poke()`. The modifier is copied verbatim from that file. Note: this write-up's metadata
dates the finding 2023-11; the Immunefi report was submitted on 2 May 2024.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.sol](patch/src/test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.sol);
[test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_patch.sol](test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_patch.sol)
runs the same `Exploit` against it. It warps to the Playground's block timestamp
(2024-01-24) first: at Forge's default timestamp of 1 the chain is still in epoch 0, where
`onlyNewEpoch` refuses every token, as in the real `Voter`.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_repeatedPokeMintsInflatedFlux` (control, original code) | PASS: 4 pokes in one transaction, 4 FLUX minted (4x one epoch's 1 FLUX) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `TOKEN_ALREADY_VOTED_THIS_EPOCH`; 0 FLUX unclaimed, 0 FLUX minted |
| `test_patched_onePokePerEpochAccruesOnce` (functionality) | PASS: first poke accrues 1 FLUX and sets `lastVoted`, a repeat reverts, 1 FLUX claimed |
| `test_patched_pokeWorksAgainNextEpoch` (functionality) | PASS: one poke in each of two epochs accrues 2 FLUX, all claimed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Voter`. "Go to the fix" stops on the `onlyNewEpoch` check that
reverts the second `poke()`.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: all 3 tests PASS:
#   test_exploit_repeatedPokeMintsInflatedFlux (full attack: 4x FLUX minted)
#   test_buggyVoter_accrualMultipliesPerCall   (isolates: N calls -> Nx accrual)
#   test_control_fixedVoter_blocksSecondPokeSameEpoch (control: guard blocks 2nd call)
```

PoC source: [test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp.sol](test/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu_exp.sol)
— the verbatim vulnerable (guardless) `poke()` plus a minimal `FluxToken`/`VotingEscrow`
reduction, the repeated-accrual demonstration, and a control test with the guard restored.

> Note: `VotingEscrow.claimableFlux` is reduced to a fixed per-token constant (the
> real veALCX derives it from locked balance/boost) — out of scope for this
> reduction, but the vulnerable missing-guard mechanism and its unbounded-accrual
> consequence are verbatim and faithful.

---

*Reference: finding **#38109** by **infosec_us_team** via [Immunefi](https://immunefi.com) against [alchemix-finance/alchemix-v2-dao](https://github.com/alchemix-finance/alchemix-v2-dao) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/38109-unauthorized-minting-of-unlimited-flux-in-1-transaction-immu.md)*
