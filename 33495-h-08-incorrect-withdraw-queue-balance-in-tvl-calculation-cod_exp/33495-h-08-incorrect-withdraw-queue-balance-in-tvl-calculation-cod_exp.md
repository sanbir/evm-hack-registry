# Renzo — incorrect withdraw queue balance in TVL calculation

> **Vulnerability classes:** precision-loss · data-corruption/price-manipulation

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod_exp.sol](test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — withdraw-queue TVL uses the wrong collateral index, understating TVL and minting excess shares** |
| **Protocol** | Renzo |
| **Vulnerable code** | `RestakeManager` |
| **Bug class** | precision-loss |
| **Finding** | Code4rena — Renzo, 2024-04 · #33495 · reporter **josephdara** |
| **Report** | [code4rena.com/reports/2024-04-renzo](https://code4rena.com/reports/2024-04-renzo) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. TVL loops ODs (i) then collateral tokens (j).
2. Withdraw-queue oracle call uses collateralTokens[i] for price but balanceOf token j.
3. With 1 OD and 3 tokens, token0 is priced 3×; tokens 1/2 ignored.
4. Deposit against understated TVL mints excess shares.

---

## The vulnerable code

See `test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.sol` — the `@> VULN` marker is on the blamed line (line 98 in the synthetic).

## Root cause

Wrong loop index on the oracle token identity for the withdraw-queue contribution.

## Preconditions

Protocol operating conditions that make the path reachable (see finding report). No exotic privileges beyond those the real call path requires.

## Attack walkthrough

From [output.txt](output.txt): the `Exploit.run()` path executes the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
flowchart TD
    A[Setup reduced protocol state] --> B[Trigger vulnerable path]
    B --> C[VULN line executes]
    C --> D[Harm asserted]
```

## Impact

Miscalculated TVL drives mint/redeem; excess shares dilute honest LPs.

## Fix

**Price each withdraw-queue balance with its own collateral token.** In `calculateTVLs`, the
withdraw-queue lookup passes `collateralTokens[j]`, the token whose queue balance it reads, to the
oracle instead of `collateralTokens[i]`, the operator-delegator index. That one index is the only
change: storage layout, interface and the operator-delegator leg are as before. This is the fix
Renzo shipped ([PR #87, commit 2e4f4c6](https://github.com/Renzo-Protocol/Contracts/pull/87/commits/2e4f4c6701ed004c2f10addde2d3089ac1b3d032)).

```diff
                 // record token value of withdraw queue
                 if (!recorded) {
                     // FIX: use collateralTokens[j] for the oracle token identity
-                    totalTvl += renzoOracle.lookupTokenValue(address(collateralTokens[i]), collateralTokens[j].balanceOf(withdrawQueue)); // @> VULN: index i not j
+                    totalTvl += renzoOracle.lookupTokenValue(address(collateralTokens[j]), collateralTokens[j].balanceOf(withdrawQueue)); // FIX: index j for both price and balance
                 }
```

**Why it stops the exploit.** With one operator delegator, `i` is always 0, so the vulnerable
lookup prices the queue's 1 token0, 1 token1 and 1 token2 at token0's $1 each: the queue adds $3
instead of $111. In the PoC's run the operator delegator (the `Exploit`, which deployed the
manager) also holds 10 token0, so `calculateTVLs` returns 13e18 against a correct 121e18, and the
second 1e18 token0 deposit mints 76923076923076923 shares, about 9.3x the 8264462809917355 a
correct $121 TVL would give. With the fix `calculateTVLs` returns 121e18, the run's check
`require(buggyTvl < correctTvl)` reverts with `TVL not understated` before either deposit, and no
shares are minted. Replaying the two deposits on the patched state, the second one mints
8196721311475409 shares, exactly `1e18 * totalSupply / TVL` at the full $122 TVL.

**Provenance.** The Code4rena finding recommends changing the index to `collateralTokens[j]`;
Renzo confirmed it and shipped that change in PR #87, which the
[2024-06 mitigation review](https://github.com/code-423n4/2024-06-renzo-mitigation) lists for
H-08 and the wardens confirmed (e.g. [mitigation issue #12](https://github.com/code-423n4/2024-06-renzo-mitigation-findings/issues/12)).
The patch applies the same change to the PoC's reduced `calculateTVLs`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.sol](patch/src/test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.sol);
[test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod_patch.sol](test/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: TVL 13e18 vs correct 121e18; second deposit mints 76923076923076923 shares |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `TVL not understated`; 0 shares minted, attacker keeps 10 token0; TVL 121e18 = correct; replayed second deposit mints the fair 8196721311475409 shares |
| `test_patched_tvlCountsEveryCollateral` (functionality) | PASS: a queue holding only token2 is valued at $100; all three at $111; deposits price against the full TVL (10e18 shares, then 10e18 * 10e18 / 121e18) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the queue lookup that now uses `collateralTokens[j]`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/33495-h-08-incorrect-withdraw-queue-balance-in-tvl-calculation-cod.md)
- [Code4rena report](https://code4rena.com/reports/2024-04-renzo)
- Protocol source: https://github.com/code-423n4/2024-04-renzo
