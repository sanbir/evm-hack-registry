# Chat points manipulation via custom Uniswap V4 pools

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.md -->
<!-- date: 2025-05 -->

| Field | Value |
|-------|-------|
| Protocol | Semantic Layer |
| Severity | high |
| Source | AuditVault / https://github.com/spearbit/portfolio/blob/master/pdfs/Semantic-Layer-Spearbit-Security-Review-May-2025.pdf |
| Harm | Full chat points for ~1% capital via unvalidated custom pool key |

## TL;DR

Full chat points for ~1% capital via unvalidated custom pool key

## Vulnerable code

See the synthetic reproduction in `test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.sol` — the blamed line is marked `// @> VULN`.

## Root cause

Faithful reduction of the AuditVault finding. The vulnerable line is preserved so the Playground locator points at the real bug, not scaffolding.

## Attack walkthrough

1. Deploy the reduced protocol pieces via the `Exploit` constructor.
2. `run()` performs the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant T as Target
    A->>V: trigger vulnerable path
    V->>V: @> VULN line executes
    V->>T: harm materializes
    A->>A: assert harm
```

## Impact

Full chat points for ~1% capital via unvalidated custom pool key

## Taxonomy

- severity/high
- sector/dex
- platform/auditvault

## Fix

**Only accept the official WETH/SVF pool key attached to this hook in addLiquidity.** The two
checks the reduction's own comment names become real `require`s at the top of
`SVFHook.addLiquidity`: the key's `hooks` must be `SVFHook` itself and its currencies must be the
official WETH/SVF pair. Nothing else changes: same storage, same external interface, and the
now-unreachable discounted branch is left in place so the line numbers stay put.

```diff
         // Intended: only the official WETH/SVF pool attached to this hook.
-        // FIX: require(key.hooks == address(this), "invalid hook");
-        //      require(key.currency0 == address(weth) && key.currency1 == address(svf), "pair");
+        require(key.hooks == address(this), "invalid hook"); // FIX: reject pool keys with another hook
+        require(key.currency0 == address(weth) && key.currency1 == address(svf), "pair"); // FIX: official pair only
```

**Why it stops the exploit.** The attack passes a pool key with the real WETH/SVF pair but
`hooks = 0xBAD`, which in the vulnerable code takes the path that charges 1% of the fair cost
and still credits full chat points. With the fix that key is rejected before any cost is
computed: `run()` reverts with `invalid hook`, the Exploit's `chatPoints` and the hook's
`totalPoints` stay 0, and its 10 WETH / 10 SVF (plus 1 wei each) never leave it. Honest
deposits through the official key still pay the full cost and earn the same points.

**Provenance.** Spearbit recommended validating the user-supplied pool keys so they match the
expected Uniswap V4 pool that uses `SVFHook`. Semantic Layer replied "Fixed in PR 5" and Spearbit
verified the fix, but that PR is in a non-public repository, so its code could not be adopted
verbatim. The patch implements the recommendation in the reduced contract (hook address and
currency pair; the real hook could equally compare the key's `PoolId` with the stored official pool).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.sol](patch/src/test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.sol);
[test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools_patch.sol](test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1000e18 chat points credited for about 10e18 WETH and 10e18 SVF |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `invalid hook`; 0 chat points, 0 total points, attacker balances unchanged |
| `test_patched_officialPoolStillAwardsPointsAtFullCost` (functionality) | PASS: official key, 1000e18 points for the full 1000e18 WETH and 1000e18 SVF |
| `test_patched_rejectsWrongPairOnOfficialHook` (functionality) | PASS: the official hook with a non-WETH/SVF pair reverts with `pair` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the hook check that now reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.md
- Original report: https://github.com/spearbit/portfolio/blob/master/pdfs/Semantic-Layer-Spearbit-Security-Review-May-2025.pdf
- Reduced from: Spearbit Semantic Layer May 2025 (SVFHook.addLiquidity)
