# Buck Labs: Stale totalExcludedSupply (1

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l.md -->

## Root cause

Stale totalExcludedSupply (1,000,000e18) exceeds the shrunken totalSupply (100,000e18) after an excluded whale's tokens are burned through the hook, so configureEpoch()'s totalSupply()-totalExcludedSupply underflows and reverts permanently, freezing the 50,000e18 reward-USDC pool (rewards distribution can never be configured).

```solidity

    function _handleOutflow(address from, uint256 amount) internal {
        AccountState storage s = accounts[from];
        s.balance -= amount; // @> BUG: excluded-account outflow never decrements totalExcludedSupply -> drift, then underflow DoS
    }

```

## Why it's exploitable here

Stale totalExcludedSupply (1,000,000e18) exceeds the shrunken totalSupply (100,000e18) after an excluded whale's tokens are burned through the hook, so configureEpoch()'s totalSupply()-totalExcludedSupply underflows and reverts permanently, freezing the 50,000e18 reward-USDC pool (rewards distribution can never be configured).

## Attack path

```mermaid
flowchart TD
  S0["Gate outflow hook to real holders"]
  S1["Outflow hook on burn or transfer"]
  S2["Cut balance, not excluded supply"]
  S3["Configure epoch reward distribution"]
  S4["Fixed rewards engine variant"]
  H["Stale totalExcludedSupply (1,000,000e18) exceeds the shrunken totalSup"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L160** — Gate outflow hook to real holders: Setup: only runs the outflow bookkeeping for genuine holders, skipping mints (`from==0`) and the token's own transfers.
2. **L168** — Outflow hook on burn or transfer: The per-holder bookkeeping hook that fires whenever `from` sends or burns tokens, meant to keep the reward accounting in sync.
3. **L170** — Cut balance, not excluded supply: Reduces the excluded holder's balance on burn but never decrements `totalExcludedSupply`, leaving that aggregate stale above `totalSupply`.
4. **L179** — Configure epoch reward distribution: Later computes `totalSupply() - totalExcludedSupply`; once the stale excluded figure exceeds real supply this underflows and reverts forever.
5. **L190** — Fixed rewards engine variant: Setup: the corrected `RewardsEngineFixed` contract used for comparison, which keeps excluded supply in sync on outflow.
6. **L197** — Per-account state mapping: Setup: stores each account's balance and exclusion flag used by the reward bookkeeping.
7. **L202** — Token-only access modifier: Setup: restricts the outflow hook so only the token contract may invoke it.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Stale totalExcludedSupply (1,000,000e18) exceeds the shrunken totalSupply (100,000e18) after an excluded whale's tokens are burned through t**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Update totalExcludedSupply on every excluded account's balance change.** The token hook's
`_handleOutflow` now subtracts `amount` from `totalExcludedSupply` when the sender is excluded, and
`_handleInflow` adds `amount` when the recipient is excluded (mints and burns go through the same two
handlers). Nothing else in `RewardsEngine` changes: same storage layout, same external interface.
This is the change Buck Labs shipped in commit 8105ffb, as described in Spearbit's fix verification in
the [Strong DAO review](https://github.com/spearbit/portfolio/blob/master/pdfs/Strong-DAO-Spearbit-Security-Review-December-2025.pdf).

```diff
     function _handleOutflow(address from, uint256 amount) internal {
         AccountState storage s = accounts[from];
-        s.balance -= amount; // @> BUG: excluded-account outflow never decrements totalExcludedSupply -> drift, then underflow DoS
+        if (s.excluded) totalExcludedSupply -= amount; // FIX: an excluded sender's outflow leaves the excluded supply
+        s.balance -= amount;
     }
 
     function _handleInflow(address to, uint256 amount) internal {
         AccountState storage s = accounts[to];
-        s.balance += amount; // BUG (mirror): excluded-account inflow never increments totalExcludedSupply
+        if (s.excluded) totalExcludedSupply += amount; // FIX: an excluded recipient's inflow joins the excluded supply
+        s.balance += amount;
     }
```

**Why it stops the exploit.** The attack excludes the whale (1,000,000e18), then burns all of the
whale's tokens through the hook, which shrinks `totalSupply` to Alice's 100,000e18. On the original
code `totalExcludedSupply` stays at 1,000,000e18 and `configureEpoch()` underflows on
`totalSupply() - totalExcludedSupply`. With the fix the burn takes `totalExcludedSupply` to 0, so
`configureEpoch()` sets `currentEligibleSupply` to 100,000e18 and the 50,000e18 reward pool stays
distributable. The PoC's own check `require(configureReverted, "expected DoS: configureEpoch must revert")`
then fails, so `run()` reverts and no LOCKED-USDC is marked at the sink.

**Provenance.** Spearbit (R0bert) rated the finding High. Buck Labs answered "Fixed in commit 8105ffb", and
Spearbit verified that `src/rewards/RewardsEngine.sol` now adjusts `totalExcludedSupply` in
`_handleOutflow` and `_handleInflow` when `s.excluded`. The Buck Labs repository is not public, so
the patch applies that described change to the PoC's `RewardsEngine` (one added line in each handler);
it is also the audit's recommendation. The PoC's `RewardsEngineFixed` control contract is left as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l.sol](patch/src/test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l.sol);
[test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l_patch.sol](test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_excludedSupplyDrift_bricksEpochConfig` (control, original code) | PASS: `totalExcludedSupply` stays at 1,000,000e18 while `totalSupply` is 100,000e18; `configureEpoch()` reverts with an arithmetic underflow; 50,000e18 reward pool stranded |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "expected DoS: configureEpoch must revert"; nothing marked at the sink; the same sequence configures the epoch with `currentEligibleSupply` = 100,000e18 |
| `test_patched_excludedSupplyTracksBalances` | PASS: through a mint to the excluded whale, transfers out of and into it, a transfer between non-excluded holders and un-excluding, `totalExcludedSupply` always equals the whale's balance, and `configureEpoch()` uses the non-excluded supply |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed engine. "Go to the fix" stops in `_handleOutflow` during the whale's
burn, where the 1,000,000e18 now leaves `totalExcludedSupply`.
