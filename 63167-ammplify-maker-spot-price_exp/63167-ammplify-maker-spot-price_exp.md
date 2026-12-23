# Ammplify maker spot-price manipulation — AuditVault 63167

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63167.md -->
<!-- date: 2025-09 -->

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/defi/fee-manipulation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 63167 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/63167-ammplify-maker-spot-price.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Maker deposits value liquidity using a manipulable Uniswap spot price.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/63167-ammplify-maker-spot-price.sol](test/63167-ammplify-maker-spot-price.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Value the maker deposit at the larger of the spot and TWAP prices.** `depositMaker` now prices
the deposit at `max(spotPrice, twapPrice)` instead of the spot price alone. `manipulate`, which
stands for a Uniswap swap, now also records the pool's oracle observation the way Uniswap V3
does: once per block, with the price from before the swap. The two new state variables are
appended after `liquidity`; the functions and their signatures are unchanged.

```diff
 contract Vulnerable {
-    uint256 public spotPrice = 100; uint256 public liquidity; function manipulate(uint256 p) external { spotPrice = p; } function depositMaker(uint256 amount) external returns (uint256) { liquidity += amount; return amount * spotPrice; }
+    uint256 public spotPrice = 100; uint256 public liquidity; uint256 public twapPrice = 100; uint256 public twapBlock; function manipulate(uint256 p) external { if (block.number > twapBlock) { twapPrice = spotPrice; twapBlock = block.number; } spotPrice = p; } function depositMaker(uint256 amount) external returns (uint256) { liquidity += amount; return amount * (spotPrice > twapPrice ? spotPrice : twapPrice); }
 }
```

**Why it stops the exploit.** The attack swaps the spot price from 100 down to 1 and deposits in
the same transaction, so the deposit is valued at the manipulated price (100 units valued at 100
instead of 10000). With the fix the swap still moves the spot price to 1, but the TWAP keeps the
pre-swap 100, and the deposit is priced at `max(1, 100) = 100`: it is valued at 10000, the check
`== 100` fails and `success` stays `false`. A price move that has settled over a block is still
honoured, so honest deposits follow the market.

**Provenance.** The Sherlock report recommends dropping the fee "equivalent liquidity" on maker
deposits and taking a share of fees from the depositor instead. Ammplify shipped a different fix
in its public repository: `PoolLib.getEquivalentLiq` now also takes a TWAP price and returns the
larger of the spot-based and TWAP-based equivalent liquidity
([AmmplifyPublic commit 79ab2f9](https://github.com/itos-finance/AmmplifyPublic/commit/79ab2f9283ad4989a7feea7682e15b17cd48ec03),
following "use twap in equivalent price"). The larger value raises the share price a new maker
pays, so a same-block swap can no longer make the deposit cheaper for the depositor. The reduced
model has no fee/share split, so the same rule is applied to the one price-dependent value it
has, the deposit's valuation. The model's swap had no oracle at all; the observation write added
to `manipulate` is what Uniswap V3 itself does on the first swap of a block.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63167-ammplify-maker-spot-price.sol](patch/src/test/63167-ammplify-maker-spot-price.sol);
[test/63167-ammplify-maker-spot-price_patch.sol](test/63167-ammplify-maker-spot-price_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after the swap to price 1, `depositMaker(100)` returns 100 and `success` is `true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: spot price is 1, TWAP stays 100, the deposit is valued at 10000; `success` stays `false` |
| `test_patched_depositValuedAtFairPrice` (functionality) | PASS: an unmanipulated deposit is valued at the spot price 100; after a real move to 80 settles over a block, the TWAP is 80 and deposits are valued at 80 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. The changed code is `depositMaker` in `Vulnerable`, line 7
of the same file (marked +). The exploit creates that contract itself and the Playground has no
separate source view for it, so "Go to the fix" stops on the exploit's `bug.depositMaker(100)`
call (line 19), where the deposit is now priced at the TWAP instead of the pushed-down spot price.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63167.md
- Original report: https://github.com/sherlock-audit/2025-09-ammplify-judging
- Synthetic reduction: test/63167-ammplify-maker-spot-price.sol (local reduction)

*Reference: [AuditVault finding 63167](https://github.com/Auditware/AuditVault/blob/main/findings/63167.md)*
