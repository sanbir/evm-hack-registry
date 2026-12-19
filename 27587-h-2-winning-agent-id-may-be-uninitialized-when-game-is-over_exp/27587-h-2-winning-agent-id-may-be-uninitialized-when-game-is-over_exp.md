# The winning agent's id stays 0, so the 1,000 grand prize cannot be claimed

> **Vulnerability classes:** vuln/data/uninitialized · vuln/dos/frozen-funds
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over.md -->
<!-- date: 2023-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 prize tokens stay in the game. The winner's claim reverts |
| **Vulnerable contract** | `Infiltration27587.claimGrandPrize` (reduction of LooksRare `Infiltration`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `agents[1].agentId` is written only on a swap, so an unswapped winner has id 0 and the ownership check reverts |

## TL;DR

Rank 1 is the winner, and that record's `agentId` is set only when two agents are swapped. If the winner was never swapped, the id stays 0. `claimGrandPrize` uses that id to check ownership. Id 0 has no owner, the claim reverts, and the 1,000 prize stays in the contract. Seating the same winner with id 1 pays the 1,000 out.

## Background

Sherlock 2023-10 LooksRare Infiltration, issue 31. `agents` is a rank-indexed mapping. A kill or an escape writes `agentId` on the slot that moves. The agent who is already at rank 1 and is never moved keeps the zero default. `claimGrandPrize` reads `agents[1].agentId` and calls `_assertAgentOwnership`. Zero is not a valid agent id, so the check reverts. The fix accepted in pull requests 153 and 178 is to treat a zero id as 1.

## The vulnerable code

```solidity
uint256 agentId = agents[1].agentId;
// @> VULN: rank 1 was never swapped, so agentId is still 0. There is no owner for id 0 and the prize claim reverts.
require(agentId != 0 && ownerOf[agentId] == caller, "not winner");
```

## Root cause

The id is lazy, and the claim treats zero as "not the winner" rather than "this slot was never swapped, so the id is the rank". The owner was stored. The id was not.

## Preconditions

- The game is over and rank 1 is the winner.
- That rank was never swapped, so `agentId` is still 0.
- The prize pool is non-zero. Here it is 1,000.

## Attack walkthrough

1. The game holds 1,000 ([output.txt:9](output.txt)).
2. The stored winner id is 0 ([output.txt:11](output.txt)).
3. The claim reverts and the game still holds 1,000 ([output.txt:13](output.txt)).
4. Control seats the winner as id 1 ([output.txt:15](output.txt)) and pays 1,000 ([output.txt:17](output.txt)).
5. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    seat["Winner is seated at rank 1 and never swapped"] --> zero["agentId stays 0"]
    zero --> claim["claimGrandPrize rejects id 0"]
    claim --> stuck["1000 prize stays in the game"]
    stuck --> ctrl["Control seats id 1 and pays the 1000"]
```

## Impact

The winner cannot take the grand prize. 1,000 stays in the contract. The control claim pays that 1,000 to the same winner.

## Remediation

If `agents[1].agentId` is 0, use 1. That is the default the LooksRare fix applies inside `claimGrandPrize` before the ownership check.

## Fix

**Treat an unswapped rank-1 id of 0 as agent 1.** `claimGrandPrize` keeps a local id and, when `agents[1].agentId` is 0, sets that local id to 1 before the ownership check. It then reads `ownerOf` for the resolved id. When that entry is `address(0)`, the claim uses `agents[1].owner`, the address `seatWinner` stored for the unswapped winner. An owner of `address(0)` is rejected. The storage layout and the function arguments are unchanged. This is the default LooksRare accepted for this claim ([pull request 178](https://github.com/LooksRare/contracts-infiltration/pull/178)).

```diff
    function claimGrandPrize(address caller) external returns (uint256 paid) {
        uint256 agentId = agents[1].agentId;
-        // @> VULN: rank 1 was never swapped, so agentId is still 0. There is no owner for id 0 and the prize claim reverts.
-        require(agentId != 0 && ownerOf[agentId] == caller, "not winner");
+        // FIX: an unswapped rank 1 keeps id 0. That slot is agent 1.
+        if (agentId == 0) agentId = 1;
+        address owner = ownerOf[agentId];
+        // No agent NFT here: the unswapped winner is stored on the rank.
+        if (owner == address(0)) owner = agents[1].owner;
+        require(owner != address(0) && owner == caller, "not winner");
        paid = prize.balanceOf(address(this));
        prize.transfer(caller, paid);
```

**Why it stops the exploit.** `run()` calls `seatWinner(address(this), false)`. The stored id stays 0 and `ownerOf[1]` stays empty, with the winner on `agents[1].owner`. The patched claim resolves the id to 1, reads that owner, and `prize.transfer` sends 1000e18. The game's balance is 0 and the caller holds 1000e18. `run()` requires `claimReverted`, which is false after that payment, so the call reverts with `claim` and the whole run rolls back.

**Provenance.** The accepted mitigation on [Sherlock issue 31](https://github.com/sherlock-audit/2023-10-looksrare-judging/issues/31) is `if (agentId == 0) agentId = 1` before `_assertAgentOwnership`. LooksRare linked that change from [pull request 153](https://github.com/LooksRare/contracts-infiltration/pull/153) and [pull request 178](https://github.com/LooksRare/contracts-infiltration/pull/178); the judging thread records SergeKireev's LGTM. Both pull request pages return 404, so this patch follows the diff published on the issue. Production code then calls ERC-721 `ownerOf(1)`, which is set at mint. This reduction's `seatWinner(owner, false)` stores the winner on the rank and leaves `ownerOf[1]` unset, so the claim reads `agents[1].owner` in that case. Rejecting `address(0)` keeps an empty seat from transferring the prize to the zero address. A seat made with `seatWinner(owner, true)` still pays `ownerOf[1]`.

**Verified with Foundry.** The patched contracts are [patch/src/test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over.sol](patch/src/test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over.sol). [test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over_patch.sol](test/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over_patch.sol) runs the same `Exploit` against them.

```bash
cd 27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_prize_locked` (control, original code) | PASS: parked 1000e18, winner id 0, stuck 1000e18, control id 1, control paid 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claim`; the same unswapped seat pays 1000e18 and leaves 0; the stored id stays 0 |
| `test_patched_claimPaysSeatedWinner` (functionality) | PASS: initialized winner paid 1000e18; unswapped winner paid 1000e18; a stranger and an empty seat leave 1000e18; a second claim pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed claim. "Go to the fix" stops on the line that reads a zero rank-1 id as agent 1.

## How to reproduce

```bash
cd 27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over_exp
forge test -vv
```

## Sources

- AuditVault finding: [27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over](https://github.com/Auditware/AuditVault/blob/main/findings/27587-h-2-winning-agent-id-may-be-uninitialized-when-game-is-over.md)
- Sherlock, LooksRare Infiltration, October 2023, issue 31. `Infiltration.sol` `claimGrandPrize`.
