# Autonomint cross-chain price desync — AuditVault 45459

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45459.md -->
<!-- date: 2024-11 -->

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/logic/state-update

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 45459 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/45459-autonomint-cross-chain-price.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

lastEthPrice is updated on one chain without synchronizing the other chain.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/45459-autonomint-cross-chain-price.sol](test/45459-autonomint-cross-chain-price.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Sync the new lastEthPrice to the other chain.** `setA` now writes the new price to both
chains' copy, `lastEthPriceA` and `lastEthPriceB`, in the same call. That is the only change: one
statement added on the same line; the storage layout, the interface and the `Exploit` are as before.

```diff
 contract Vulnerable {
-    uint256 public lastEthPriceA = 100; uint256 public lastEthPriceB = 100; function setA(uint256 p) external { lastEthPriceA = p; } function priceB() external view returns (uint256) { return lastEthPriceB; }
+    uint256 public lastEthPriceA = 100; uint256 public lastEthPriceB = 100; function setA(uint256 p) external { lastEthPriceA = p; lastEthPriceB = p; /* FIX: sync lastEthPrice to the other chain */ } function priceB() external view returns (uint256) { return lastEthPriceB; }
 }
```

**Why it stops the exploit.** The harm is the stale price on the second chain: after chain A
moves from 100 to 200, chain B still reads 100, so a CDS deposit or withdrawal there computes its
gain/loss from 100 and counts the same 100 -> 200 move a second time in the shared cumulative
value. With the fix `setA(200)` also sets chain B to 200. The same `attack()` completes, but
`priceB()` returns 200, so `success` stays false: both chains hold 200 and the move is counted
once. No ETH moves in this model; the profit is 0 on both versions.

**Provenance.** The finding's mitigation ([Sherlock issue #533](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/533)):
sync `lastEthPrice` with the other chain. The issue is labelled Sponsor Confirmed / Will Fix and
the Sherlock bot links Autonomint's fix PR (`Autonomint/Blockchain#15`), but that repository is
private, so the shipped code could not be checked. In the protocol the price would travel with the
omnichain data that already carries `cumulativeValue` to the other chain; the reduced model keeps
the two chains' copies as `lastEthPriceA` and `lastEthPriceB`, so the update writes both.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45459-autonomint-cross-chain-price.sol](patch/src/test/45459-autonomint-cross-chain-price.sol);
[test/45459-autonomint-cross-chain-price_patch.sol](test/45459-autonomint-cross-chain-price_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after `setA(200)` chain A reads 200, chain B still reads 100, `success` = true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` completes with `success` = false; chain A 200, chain B 200, 0 re-counted on chain B |
| `test_patched_priceUpdatesStayInSync` (functionality) | PASS: updates to 3500, 4000, 3000, 3000 are each recorded, and both chains agree after every one |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops inside `setA` in the `Vulnerable`
contract, on the line that now writes the new price to both chains.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45459.md
- Original report: https://github.com/sherlock-audit/2024-11-autonomint-judging
- Synthetic reduction: test/45459-autonomint-cross-chain-price.sol (local reduction)

*Reference: [AuditVault finding 45459](https://github.com/Auditware/AuditVault/blob/main/findings/45459.md)*
