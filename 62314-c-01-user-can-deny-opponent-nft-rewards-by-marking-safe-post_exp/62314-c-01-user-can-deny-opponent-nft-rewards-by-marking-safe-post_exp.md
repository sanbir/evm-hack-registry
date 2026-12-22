# Beetle — marking a beetle safe after a loss blocks the opponent's NFT

> **Vulnerability classes:** vuln/logic/missing-check · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post_exp.sol](test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.md -->
<!-- date: 2025-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **CRITICAL** — the opponent receives **0** beetles and **1** beetle stays locked on the loser's stake |
| **Protocol** | Beetle `BeetleBattleGame` |
| **Vulnerable code** | `markBeetleSafe` writes `safeBeetle[msg.sender] = _tokenId` with no battle check |
| **Bug class** | Post-battle shield blocks `claimBeetleFromVictory` |
| **Finding** | Shieldify — Beetle, August 2025 · id 62314, report C-01 |
| **Report** | [Beetle-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beetle-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.md) |
| **Status** | Team fixed the timing. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`markBeetleSafe` checks that the caller staked the token and then stores it as that player's safe beetle. It does not look at whether a battle for that token has already been lost. `claimBeetleFromVictory` will not transfer a safe beetle.

The loser waits until battle 1 names the opponent as the winner, calls `markBeetleSafe(1)`, and the opponent's claim returns without a transfer. The opponent's balance stays **0**. The game still holds **1** beetle, staked to the loser.

## The vulnerable code

```solidity
function markBeetleSafe(uint256 _tokenId) public {
    if (isStaked[_tokenId] != msg.sender) revert InvalidTokenOwner();
    safeBeetle[msg.sender] = _tokenId; // @> VULN: allowed after the battle is already lost
    emit SafeBeetleUpdated(msg.sender, _tokenId);
}
```

The claim then hits `if (safeBeetle[loser] == tokenId)` and returns. The transfer to the winner does not run.

The fix reverts `markBeetleSafe` when `battleOf[tokenId]` is already set.

## Root cause

Safety is only an ownership check. The battle result is not an input, so the loser can change `safeBeetle` after the winner is known and before the claim.

## Preconditions

- The attacker has staked beetle 1.
- A battle already records the opponent as the winner and beetle 1 as the stake.
- `claimBeetleFromVictory` refuses to move a beetle that is the loser's `safeBeetle`.

## Attack walkthrough

1. Mint beetle 1 to the attacker and stake it. The game holds the NFT.
2. Finish the battle. The opponent is the winner.
3. The attacker calls `markBeetleSafe(1)`. The assignment stores token 1.
4. The opponent calls `claimBeetleFromVictory(1)`. The safe-beetle check returns early.
5. The opponent's balance is **0**. The game's balance is **1**. The stake still names the attacker.

Control: `markBeetleSafe` reverts with `TooLate` once the battle exists. The claim then transfers beetle 1 to the opponent. The opponent's balance is **1** and the game's balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["Attacker stakes beetle 1"] --> B["Battle ends with the opponent as winner"]
  B --> C["Attacker calls markBeetleSafe on token 1"]
  C --> D["safeBeetle is stored with no timing check"]
  D --> E["Opponent claim sees the safe beetle and returns"]
  E --> F["Opponent balance stays 0 and the game still holds the beetle"]
```

## Impact

The winner cannot take the **1** beetle the battle awarded. It stays locked in the game under the loser's stake. The opponent's balance remains **0**.

## Remediation

Allow `markBeetleSafe` only while staking, or reject it when a battle for that token is already recorded. The fixed function reverts with `TooLate` in that case, and the claim transfers the beetle to the winner.

## Fix

**Refuse to mark a beetle safe once it is recorded in a battle.** `markBeetleSafe` gains one
check: it reverts with `battle already recorded` when `battleOf[_tokenId]` is set, before it
stores the shield. The check replaces the `VULN` comment line, so no other line moves; the
ownership check, the claim, the storage layout and the interface are unchanged.

```diff
     function markBeetleSafe(uint256 _tokenId) public virtual {
         if (isStaked[_tokenId] != msg.sender) revert InvalidTokenOwner();
-        // @> VULN: no timing check, so the loser can shield this NFT after the battle
+        if (battleOf[_tokenId] != 0) revert("battle already recorded"); // FIX: no shield once the beetle is in a battle
         safeBeetle[msg.sender] = _tokenId;
 
         emit SafeBeetleUpdated(msg.sender, _tokenId);
```

**Why it stops the exploit.** The attack needs `markBeetleSafe(1)` to store the shield after
battle 1 has named the opponent as the winner. With the fix that call reverts with
`battle already recorded`, and `run()` reverts with it, so no shield is stored and the claim it
used to block never runs. Taken step by step against the patched game, the post-battle mark
reverts and `claimBeetleFromVictory(1)` transfers beetle 1 to the opponent (opponent balance
**1**, game balance **0**). A beetle marked safe before any battle keeps its protection.

**Provenance.** Shieldify recommended restricting `markBeetleSafe()` to the staking process, or
requiring a signer authorization, so it cannot be used after a battle. Beetle marked C-01 Fixed at
fix-review commit `b8ed61a`, but neither the fix-review repository nor the reviewed one is public,
so the shipped code could not be checked. In this model a battle is recorded in `battleOf`, so the
check rejects a token that already has a battle: the same rule as the PoC's `GameFixed` control,
applied to the vulnerable `Game`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.sol](patch/src/test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.sol);
[test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post_patch.sol](test/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_opponent_receives_no_beetle` (control, original code) | PASS: opponent balance 0, 1 beetle locked in the game, still staked to the loser |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `battle already recorded`; no shield stored, no claim blocked, nothing locked |
| `test_patched_winnerClaimsLostBeetle` | PASS: the post-battle mark reverts; the claim pays the opponent 1 beetle and clears the stake |
| `test_patched_markSafeBeforeBattleStillWorks` | PASS: a staker marks and moves the shield before any battle; a stranger cannot; a pre-battle safe beetle is still protected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed game. "Go to the fix" stops on the battle check that now reverts.

## Sources

- [AuditVault finding 62314](https://github.com/Auditware/AuditVault/blob/main/findings/62314-c-01-user-can-deny-opponent-nft-rewards-by-marking-safe-post.md)
- [Shieldify Beetle review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beetle-Security-Review.md)
- Vulnerable function: [BeetleBattleGame.sol at 4ab13a82](https://github.com/rshtirmer/BeetleGame-Contracts/blob/4ab13a82a1f9b7228d5c0ad3a085518a60459036/contracts/BeetleBattleGame.sol#L231)

### Taxonomy

- `severity/high`
