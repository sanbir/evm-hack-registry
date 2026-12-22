# H-4: Direct Morpho borrow misprices withdrawal-request collateral

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.md -->
<!-- date: 2025-06 -->

| Field | Value |
|-------|-------|
| Protocol | Notional Exponent |
| Severity | high |
| Source | AuditVault / https://github.com/sherlock-audit/2025-06-notional-exponent-judging |
| Harm | Over-borrow vs request-backed LTV (bad debt) when Morpho price ignores withdraw request |

## TL;DR

Over-borrow vs request-backed LTV (bad debt) when Morpho price ignores withdraw request

## Vulnerable code

See the synthetic reproduction in `test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.sol` — the blamed line is marked `// @> VULN`.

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

Over-borrow vs request-backed LTV (bad debt) when Morpho price ignores withdraw request

## Fix

**Make the strategy's Morpho oracle price return 0 when no lending-router account is set.**
`price()` first checks `t_currentAccount`: with no account (a borrow made directly on Morpho) it
returns 0, so the strategy shares count for nothing as collateral. In the router context it prices
through the request-aware `priceFor`. Storage layout and the external interface do not change.
This is the fix Notional shipped ([notional-v4 PR #10](https://github.com/notional-finance/notional-v4/pull/10/files#diff-2ac57114dd95cd7f2ec36fb64d9895e7ac22e0f702c03de327ed3cead58642f8R130)).
Notional described it as removing the ability to borrow from Morpho directly.

```diff
     /// @notice Morpho oracle - no account context.
     function price() public view returns (uint256) {
-        // No account / no request path; prices from global yield holdings.
-        // FIX: if account has a withdraw request, price at request assets.
-        return convertToAssets(1e18) * 1e18; // @> VULN: ignores withdrawal-request value
+        // Only the lending router sets t_currentAccount; a direct Morpho call has none.
+        if (t_currentAccount == address(0)) return 0; // FIX: no account context -> collateral priced at 0
+        return priceFor(t_currentAccount); // FIX: router context -> request-aware price (as convertToAssets)
     }
```

**Why it stops the exploit.** The attack prices its escrowed shares with no account set, the way
Morpho does on a direct borrow. On the original code that read returns the global rate (about 1.11
per share), while the withdrawal request is worth about 0.5 per share, so 50000000000000050001 wei
of USDC can be borrowed against 100 shares. On the patched code the same read returns 0. The
exploit's own `require(morphoPrice > correctPrice, "Morpho overprices vs request")` reverts, no
debt is booked, and Morpho keeps all 200 USDC. A direct `borrow` at a price of 0 would also fail
Morpho's `LTV` check.

**Provenance.** The Sherlock finding ([judging issue #450](https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/450))
gave no mitigation ("tbd"). Notional's fix in PR #10 adds
`if (t_CurrentAccount == address(0)) return 0;` at the top of `AbstractYieldStrategy.price()`;
that line is used here as shipped. In the real contract the rest of `price()` goes through
`convertToAssets`, which already uses the withdrawal-request value when the router has set the
account. The reduced model keeps that branch in `priceFor`, so the patched `price()` returns
`priceFor(t_currentAccount)` instead of the global rate. Only the oracle part of PR #10 is used.
Its other changes (a tracked yield-token balance, fee precision) belong to other findings.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.sol](patch/src/test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.sol);
[test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll_patch.sol](test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: borrows 50000000000000050001 wei USDC, above the request-backed limit, because Morpho prices the shares at the global rate (limit about 111 USDC) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Morpho overprices vs request`; direct `price()` is 0, Morpho keeps 200 USDC, no debt |
| `test_patched_routerBorrowStillWorks` (functionality) | PASS: router context, no request, borrows the full 100000000000000100000 wei LTV at the global rate |
| `test_patched_routerPricesWithdrawRequest` (functionality) | PASS: router context with a request, borrow capped at 50000000000000050000 wei; one wei more reverts with `LTV` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the new check in `price()` that
returns 0 for the direct Morpho read.

## Taxonomy

- severity/high
- sector/lending
- platform/auditvault

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.md
- Original report: https://github.com/sherlock-audit/2025-06-notional-exponent-judging
- Reduced from: sherlock-audit/2025-06-notional-exponent@82c87105 (AbstractYieldStrategy price/convertToAssets)
