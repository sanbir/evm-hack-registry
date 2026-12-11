# Abster Freefall: A player who staked a game in the small-pool token (USDC) claims the payout out of the lar

> **Vulnerability classes:** vuln/theft · vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t.md -->

## Root cause

A player who staked a game in the small-pool token (USDC) claims the payout out of the large-pool token (WETH) — Freefall.claim reads the pool and pays from the caller-supplied _tokenAddress without checking it equals game.tokenAddress — draining 100 WETH (the entire pool) to the attacker EOA who never wagered WETH.

```solidity

    // ─── verbatim vulnerable claim() core (finding 65079, Freefall.sol#L219) ───
    function claim(address _tokenAddress, string calldata _gameId) external {
        Pool storage pool = liquidityPool[_tokenAddress]; // @> pool chosen from caller-supplied _tokenAddress, never checked == game.tokenAddress
        uint256 onChainGameId = offChainGameIdToOnChainGameId[_gameId];
        Game storage game = games[onChainGameId];
```

## Why it's exploitable here

A player who staked a game in the small-pool token (USDC) claims the payout out of the large-pool token (WETH) — Freefall.claim reads the pool and pays from the caller-supplied _tokenAddress without checking it equals game.tokenAddress — draining 100 WETH (the entire pool) to the attacker EOA who never wagered WETH.

## Attack path

```mermaid
flowchart TD
  S0["Setup: seed a token pool"]
  S1["Setup: player places a bet"]
  S2["Operator resolves the game"]
  S3["Store win multiplier"]
  S4["Pool keyed by caller's token"]
  H["A player who staked a game in the small-pool token (USDC) claims the p"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L95** — Setup: seed a token pool: Setup: a liquidity provider funds the pool by transferring `amount` of `_tokenAddress` into the contract (e.g. 100 WETH).
2. **L104** — Setup: player places a bet: Setup: the player stakes `betAmount` of the game's own token (USDC), recording the wager they will later claim on.
3. **L119** — Operator resolves the game: Setup: `resolve` finalizes the round, recording the win multiplier before the player is allowed to claim.
4. **L121** — Store win multiplier: Saves `determinedMultiplier` for the game; this scales the payout the attacker will withdraw from the wrong pool.
5. **L126** — Pool keyed by caller's token: Root-cause bug: `claim` loads the pool for the caller-supplied `_tokenAddress`, never checking it equals `game.tokenAddress`, so any pool can be drained.
6. **L131** — Compute payout amount: Payout is `betAmount * multiplier`, but it is paid from the attacker-chosen pool token, not the token actually wagered.
7. **L147** — Fixed contract for comparison: Setup: `FreefallFixed` is the corrected variant that binds the payout token to the game's staked token.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A player who staked a game in the small-pool token (USDC) claims the payout out of the large-pool token (WETH) — Freefall.claim reads the po**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Bind claim() to the game's token and pay from that token's pool.** `claim()` now loads the
game first, requires `_tokenAddress == game.tokenAddress`, and uses `game.tokenAddress` for both
the pool it debits and the token it transfers. Nothing else changes: same storage layout, same
`claim(address,string)` interface, and the reordered lines take the slots of the old ones.

```diff
-    // ─── verbatim vulnerable claim() core (finding 65079, Freefall.sol#L219) ───
+    // ─── PATCHED claim() core (finding 65079, Freefall.sol#L219): bound to the game's token ───
     function claim(address _tokenAddress, string calldata _gameId) external {
-        Pool storage pool = liquidityPool[_tokenAddress]; // @> pool chosen from caller-supplied _tokenAddress, never checked == game.tokenAddress
         uint256 onChainGameId = offChainGameIdToOnChainGameId[_gameId];
         Game storage game = games[onChainGameId];
+        require(_tokenAddress == game.tokenAddress, "Invalid token for claim"); // FIX: the claim token must be the game's token
+        Pool storage pool = liquidityPool[game.tokenAddress]; // FIX: pool chosen from the game's token, not the caller's
 
         // payout computed from game.tokenAddress's bet
         uint256 payout = (game.betAmount * game.determinedMultiplier) / BASIS_POINTS;
 
-        pool.balance -= payout;                                  // <-- drains wrong pool
-        tokenTransfer(_tokenAddress, payout, msg.sender);        // <-- sends attacker chosen token
+        pool.balance -= payout;                                  // debits the game's own pool
+        tokenTransfer(game.tokenAddress, payout, msg.sender);    // FIX: pays in the game's token
     }
```

**Why it stops the exploit.** The attack plays a game staked with 1 USDC, resolves it at 100x and
then calls `claim(WETH, "attacker-game")` so the 100-unit payout comes out of the 100 WETH pool.
With the fix the caller's token (WETH) is compared with the game's token (USDC) before any pool
is touched, and the call reverts with `Invalid token for claim`. The revert rolls back the whole
run: the WETH pool keeps all 100 WETH and the attacker receives nothing. A claim in the game's
own token still pays out as before.

**Provenance.** This is Shieldify's recommendation for H-01 in the
[Abster Freefall security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Abster-Freefall-Security-Review.md):
add `require(_tokenAddress == game.tokenAddress, "Invalid token for claim")` and always use
`game.tokenAddress` for the pool and the transfer. The team answered "Fixed" and the report
names fix-review commit `b919089`, but the `Gaply-Labs/freefall-contract` repository is no longer
public, so the shipped code could not be checked; the patch applies the recommendation as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t.sol](patch/src/test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t.sol);
[test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t_patch.sol](test/65079-h-01-claim-allows-payouts-from-an-arbitrary-token-pool-not-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_crossTokenClaim_drainsUnwageredWethPool` (control, original code) | PASS: a 1 USDC game is paid 100 WETH; the WETH pool goes from 100 WETH to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Invalid token for claim`; replayed step by step, the WETH pool and the contract keep 100 WETH, the player gets 0 WETH |
| `test_patched_claimPaysInGameToken` (functionality) | PASS: a USDC game is paid 100 USDC from the USDC pool (WETH pool untouched); a WETH game at 2x is paid 2 WETH from the WETH pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Freefall`. "Go to the fix" stops on the new `require` that rejects
claiming a USDC game against the WETH pool.
