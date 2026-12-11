# Royco: VaultOrderbook rate check is seeded with the requested rate

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The LP's 1,000 BASE is taken while the vault will pay a REAL rate of 0 |
| **Vulnerable contract** | `VaultOrderbook.allocateOrder` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the allocator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | First loop copies `tokenRatesRequested` into the cache the check reads |

## TL;DR

The first loop in `allocateOrder` sets `tokenToRate[token] = tokenRatesRequested[i]`. The vault rate is only added after that. The comparison `tokenRatesRequested > tokenToRate` can never fail. An order that asks for REAL at 100 is filled when `previewRateAfterDeposit` returns 0, and the LP loses 1,000 BASE. Deleting that loop makes the same fill revert.

## The vulnerable code

```solidity
for (uint256 i; i < order.tokenRatesRequested.length; ++i) {
    tokenToRate[order.tokensRequested[i]] = order.tokenRatesRequested[i]; // @> VULN: cache starts at the requested rate, so the check below cannot fail
}
```

```diff
- for (uint256 i; i < order.tokenRatesRequested.length; ++i) {
-     tokenToRate[order.tokensRequested[i]] = order.tokenRatesRequested[i];
- }
```

## Root cause

The cache is initialized to the value the later loop is supposed to test. Adding a non-negative vault rate cannot make the cached value smaller than the request, so `OrderConditionsNotMet` is dead.

## Preconditions

- The LP requests REAL at rate 100 and has approved 1,000 BASE.
- The matching campaign's `previewRateAfterDeposit` is 0.

## Attack walkthrough

1. The LP approves 1,000 BASE.
2. `allocateOrder` is called with the REAL campaign.
3. The cache for REAL is set to 100 before the vault is read.
4. The vault adds 0. The check is `100 > 100`, which does not revert.
5. The book pulls 1,000 BASE.
6. The LP receives no REAL. The allocator holds the 1,000 BASE.

## Diagrams

```mermaid
flowchart TD
    A["LP requests REAL at rate 100"] --> B["Vault preview rate after the deposit is 0"]
    B --> C["VULN copies the requested rate into tokenToRate"]
    C --> D["The check compares 100 with 100 and does not revert"]
    D --> E["1000 BASE is pulled from the LP"]
    E --> F["The LP receives 0 REAL"]
```

## Impact

The LP loses 1,000 BASE on an order the vault cannot pay. The control, which starts the cache at 0, reverts and the deposit stays with the LP.

## Fix

**Stop seeding the rate cache with the requested rates.** `allocateOrder()` no longer copies
`tokenRatesRequested` into `tokenToRate` before it reads the vault, so every cache entry starts
at 0 and holds only the rate the vault will pay. Nothing else changes: the storage layout and the
external interface are the same. This is the fix Royco shipped
([commit 2129be28](https://github.com/roycoprotocol/royco/commit/2129be28f7e1e3b5ef67c57db66d2cc3ad713be8)).

```diff
     function allocateOrder(Order calldata order, bytes32[] calldata campaignIds, uint256 quantity) external {
-        for (uint256 i; i < order.tokenRatesRequested.length; ++i) {
-            tokenToRate[order.tokensRequested[i]] = order.tokenRatesRequested[i]; // @> VULN: cache starts at the requested rate, so the check below cannot fail
-            // FIX: delete this loop so every tokenToRate entry starts at 0
-        }
         for (uint256 i = 0; i < campaignIds.length; ++i) {
             uint256 rate = IVault(order.targetVault).previewRateAfterDeposit(campaignIds[i], quantity);
             tokenToRate[order.tokensRequested[i]] += rate;
```

**Why it stops the exploit.** The attack relies on the check comparing the requested rate with
itself. With the seeding loop gone, `tokenToRate[REAL]` is 0 plus the vault's preview rate of 0,
so the check `tokenRatesRequested > tokenToRate` is `100 > 0` and `allocateOrder` reverts with
`OrderConditionsNotMet` before `transferFrom`. The order is not filled and the allocator takes 0
BASE instead of 1,000. When the vault's rate meets the request, the order still fills.

**Provenance.** Cantina's recommendation was to delete the first loop so all `tokenToRate`
values start at zero; Royco's commit 2129be28 ("Fixed Faulty Cache Issue") removes exactly that
loop and nothing else. The patch removes the same loop from this PoC's `VaultOrderbook`, which
moves the rest of the file up by four lines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali.sol](patch/src/test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali.sol);
[test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_patch.sol](test/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_patch.sol)
runs the same `Exploit` against it.

```bash
cd 46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_seeded_cache_takes_lp_deposit` (control, original code) | PASS: the allocator receives the LP's 1,000 BASE, the LP gets 0 REAL |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OrderConditionsNotMet`; replayed step by step, the LP keeps 1,000 BASE and the order is not filled |
| `test_patched_orderFilledWhenVaultMeetsRequestedRate` (functionality) | PASS: with a vault rate of 100 the 1,000 BASE order fills and the cache is cleared |
| `test_patched_rateCheckBoundary` (functionality) | PASS: a vault rate 1 wei below the request reverts, 1 wei above it fills |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed order book. "Go to the fix" stops on the `OrderConditionsNotMet`
revert that the check can now reach.

## How to reproduce

```bash
cd 46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46678-rate-checks-unenforceable-due-to-faulty-cache-value-initiali.md
- Cantina Royco report, August 2024: https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf
- Royco fix commit cited by the finding: `2129be28` (the seeding loop was removed)
