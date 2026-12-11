# Royco ERC4626i — User rewards can be permissionlessly erased

> **Vulnerability classes:** vuln/access-control/missing-modifier · reward-theft · reward-accounting

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt). PoC:
> [test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy_exp.sol](test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.md -->
<!-- date: 2024-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — user rewards wiped; incentive tokens stuck in vault |
| **Protocol** | Royco — ERC4626i incentivized vault |
| **Vulnerable code** | `ERC4626i.updateUserRewards` — public overwrite of `accumulated` |
| **Bug class** | Permissionless accrual overwrite; same-block second call zeros rewards |
| **Finding** | Cantina — Royco, Aug 2024 · #46672 · reporter **Kurt Barry** |
| **Report** | [cantina_royco_august2024.pdf](https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.md) |
| **Status** | Acknowledged — ERC4626i being rewritten |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `updateUserRewards(campaignId, user)` is **public** and callable for any user.
2. It **overwrites** `userData.accumulated = (balance * elapsed * rate) / WAD` instead of accruing.
3. After a first call sets rewards and `lastUpdate = now`, a second call in the same block has `elapsed = 0` → accumulated = 0.
4. `claim()` always calls `updateUserRewards` first, so a poke + claim pays **zero**; reward tokens stay stuck.

---

## The vulnerable code

```solidity
userData.accumulated = (balanceOf[user] * elapsed * _campaignData.rate) / WAD; // @> VULN
userData.lastUpdate = block.timestamp;
```

**Fix:** use proper reward-index accumulation (`+=`); restrict updates to self / balance-changing hooks.

---

## Root cause

Overwrite-not-accrue math combined with a permissionless entrypoint and shared `lastUpdate`.

## Preconditions

- User opted into a campaign and holds shares.
- Attacker (or any contract) can call `updateUserRewards` for that user.
- A subsequent same-block interaction (e.g. `claim`) re-runs the update.

## Attack walkthrough

1. User deposits and opts into a rewards campaign (`lastUpdate = 0`).
2. Attacker calls `updateUserRewards` → non-zero `accumulated`, `lastUpdate = now`.
3. User (or attacker-triggered path) calls `claim` → second update with `elapsed = 0` → wipe → claim 0.
4. **HARM:** rewards erased; incentive tokens remain locked in the vault.

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Vault as ERC4626i
    participant User

    User->>Vault: deposit + optIntoCampaign
    Attacker->>Vault: updateUserRewards campaignId user
    Note over Vault: accumulated = earned, lastUpdate = now
    User->>Vault: claim
    Vault->>Vault: updateUserRewards again elapsed = 0
    Note over Vault: accumulated overwritten to 0
    Vault-->>User: pays 0
    Note over Vault: incentive tokens stuck
```

## Impact

Any account can erase any user's unclaimed rewards. Tokens corresponding to wiped rewards cannot be recovered by users.

## Fix

**Make updateUserRewards internal and accrue rewards with +=.** Two changes in `ERC4626i.updateUserRewards`:
the function becomes `internal`, so only the vault's own `claim` flow updates a user's rewards, and it
adds the newly earned amount to `accumulated` instead of overwriting it. The storage layout and the rest
of the interface are unchanged; the only removed entry point is the external `updateUserRewards`.

```diff
-    /// @notice PUBLIC — any account may call for any user. Overwrites accumulated.
-    function updateUserRewards(uint256 campaignId, address user) public {
+    /// @notice INTERNAL — runs only inside the vault's own flows (claim). Adds to accumulated.
+    function updateUserRewards(uint256 campaignId, address user) internal { // FIX: no third-party pokes
         UserData storage userData = userCampaign[campaignId][user];
         require(userData.optedIn, "not opted in");
         CampaignData storage _campaignData = campaigns[campaignId];
         ...
         // FIX: accumulate (+=) with proper index math; restrict to self / hooks only.
-        // Two same-block calls: first sets rewards; second has elapsed=0 → accumulated=0.
-        userData.accumulated = (balanceOf[user] * elapsed * _campaignData.rate) / WAD; // @> VULN: overwrites (not +=); permissionless
+        // Two same-block updates: the second has elapsed=0 and adds 0, so earned rewards stay.
+        userData.accumulated += (balanceOf[user] * elapsed * _campaignData.rate) / WAD; // FIX: accrues (+=) instead of overwriting
         userData.lastUpdate = block.timestamp;
     }
```

The patched copy of the `Exploit` changes only its type: it sends the same
`updateUserRewards(campaignId, user)` calldata through a one-function interface
(`IUpdateUserRewards`) declared at the end of the file.

**Why it stops the exploit.** The attack needs a third party to run the reward update for the
victim, so that the victim's own `claim` in the same block re-runs it with `elapsed = 0` and
overwrites the earned rewards with 0. In the patched vault no external function matches the
`updateUserRewards` selector, so the attacker's poke reverts with empty data and `run()` reverts with
it: no reward state is written and the vault keeps the full 120,960,000-unit incentive. Even when an
update does run twice in one block (anyone may still call `claim` for a user, which pays the user), the
second update adds 0, so nothing earned is lost.

**Provenance.** Cantina's report gives no code fix for this finding: Royco acknowledged it and
rewrote `ERC4626i` entirely, shipping it as `WrappedVault`. In the rewrite the per-user update is the
internal
[`_updateUserRewards`](https://github.com/roycoprotocol/royco/blob/d55b71c27a7d3b290e7a8d66959f2c9fdb9e362b/src/WrappedVault.sol#L401-L419),
run only from mint, burn, transfer and claim, and it accrues with `userRewards_.accumulated += ...`.
The patch applies those two properties in place. The rewrite's reward-per-token index (Cantina's
schematic in the separate finding "Reward distribution algorithm is flawed") fixes a different bug and
is not part of this patch; in this reduced model the per-share rate still over-accrues for long
elapsed times, which is why the functionality tests use hour-scale periods.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.sol](patch/src/test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.sol);
[test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy_patch.sol](test/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: non-zero rewards accrued by the poke, the victim's claim pays 0, the vault keeps all 120,960,000 units |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; nothing paid or erased; the victim then claims its 1,000 earned units in the same block |
| `test_patched_claimPaysEarnedRewards` (functionality) | PASS: a claim after one hour pays 3,600,000 units, a claim an hour later pays another 3,600,000 |
| `test_patched_sameBlockUpdatesKeepRewards` (functionality) | PASS: a stranger-triggered `claim` pays the user its hour of rewards; the user's same-block claim pays 0 more and the user keeps the full amount |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the attacker's `updateUserRewards`
call, which now reverts.

## Sources

- [AuditVault finding #46672](https://github.com/Auditware/AuditVault/blob/main/findings/46672-user-rewards-can-be-permissionlessly-erased-cantina-none-roy.md)
- [Cantina report — Royco (Aug 2024)](https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf)
- Reduced C2 synthetic from finding-quoted `updateUserRewards` formula and PoC
