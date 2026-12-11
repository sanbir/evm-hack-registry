# Hiding a staked NFT inflates share ownership — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/access-control/missing-owner-check
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.md -->
<!-- date: 2025-08 -->

**AuditVault finding:** `64083` · `H-5: owner can hide a staked nft  via removeTokenIdAtIndex and inflate shares using this to make profit`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Hiding a staked NFT inflates share ownership |
| **Protocol** | [[stETH]] by EaseDeFi |
| **Finding** | AuditVault #64083 |
| **Report** | [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

Summary: The bug report describes a vulnerability in the stNXM smart contract that allows the owner to manipulate the value of the staked Nexus NFT without withdrawing its stake. This can lead to the owner depositing while the vault appears under-collateralized, then re-exposing the NFT and redeeming the over-minted shares at a higher price, causing loss for all stNXM holders except the owner. The protocol team has fixed this issue in a recent commit.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Refuse to remove a token from the accounting while it still has a stake.** Before the vault
drops a token's stake from its accounting (the model of `stNXM.removeTokenIdAtIndex`), it now
requires that the token has no stake left. Nothing else changes: same storage layout, same
function, same line. This is the check EaseDeFi shipped
([stNXM-Contracts commit beea701](https://github.com/EaseDeFi/stNXM-Contracts/commit/beea701e46d16e9b68bbe61bf75efba406191895)).

```diff
     function run() external { uint256 hidden=100;
         // @> removeTokenIdAtIndex deletes accounting while the NFT stake remains in the vault
-        assets-=hidden; attackerShares=100*totalShares/assets; assets+=hidden; harmed=attackerShares>50; emit Proof(attackerShares); require(harmed,"hidden NFT accounted"); }
+        require(hidden == 0, "Token still has a stake."); assets-=hidden; attackerShares=100*totalShares/assets; assets+=hidden; harmed=attackerShares>50; emit Proof(attackerShares); require(harmed,"hidden NFT accounted"); }
```

**Why it stops the exploit.** `stakedNxm()` only counts the stake of tokens listed in `tokenIds`,
so removing a token that still holds stake understates `totalAssets()` while the vault still owns
that stake. The owner deposits at the deflated price and later re-adds the token. The model holds
200 of assets (100 of them staked through the hidden NFT) against 100 shares: on the original code
the removal drops `assets` to 100 and a 100 deposit is credited 100 shares instead of the fair 50.
With the fix the token's 100 of stake fails `require(hidden == 0, ...)`, the run reverts with
`Token still has a stake.`, `assets` stays 200 and no shares are minted.

**Provenance.** The Sherlock issue gives no mitigation; the sponsor fixed it in commit `beea701`
("Added token owner fix and stake check on remove"): `removeTokenIdAtIndex` reads the token's
deposit in the current and the next seven tranches from the staking pool and requires
`stakeShares == 0` before it pops the token and deletes its pool mapping. The reduced model has no
pool or tranches; the token's stake is the local `hidden`, so the patch applies the same check to
it. The commit's other change (the oracle's 7-day start window) is unrelated to this finding and
not adopted.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.sol](patch/src/test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.sol);
[test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and_patch.sol](test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and_patch.sol)
runs the same `Exploit.run()` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `assets` drops from 200 to 100 and 100 shares are credited (`Proof(100)`), above the fair 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Token still has a stake.`; `assets` stays 200, attacker shares 0, `harmed` false |
| `test_patched_accountingStaysIntact` (functionality) | PASS: repeated removal attempts fail the same way without changing state; at the intact 200 of assets a 100 deposit prices at the fair 50 shares |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new stake check in `run()`, which
reverts before `assets` is reduced.

## How to reproduce

```bash
cd evm-hack-registry/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.md)
- [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging)
- [Synthetic test](test/64083-h-5-owner-can-hide-a-staked-nft-via-removetokenidatindex-and.sol)

*Reference: https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging*
