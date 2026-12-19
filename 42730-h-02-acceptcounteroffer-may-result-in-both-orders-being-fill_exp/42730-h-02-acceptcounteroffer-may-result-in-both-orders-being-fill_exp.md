# Putty — acceptCounterOffer may result in both orders being filled

> **Vulnerability classes:** wrong-condition · frontrun · frontrun-exposure

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill_exp.sol](test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.md -->
<!-- date: 2022-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — frontrun fill of original order + acceptCounterOffer fills both → double leverage** |
| **Protocol** | Putty |
| **Vulnerable code** | `PuttyV2` |
| **Bug class** | wrong-condition |
| **Finding** | Code4rena — Putty, 2022-06 · #42730 · reporter **hyh / kirk-baird et al.** |
| **Report** | [code4rena.com/reports/2022-06-putty](https://code4rena.com/reports/2022-06-putty) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. acceptCounterOffer cancels originalOrder then fills the counter order.
2. cancel() does not revert if the order was already filled.
3. Frontrunner fills original first; cancel is a no-op; counter still fills.
4. Maker ends twice leveraged with both order collaterals locked.

---

## The vulnerable code

See `test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.sol` — the `@> VULN` marker is on the blamed line (line 79 in the synthetic).

## Root cause

cancel marks cancelled without requiring the order is unfilled.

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

Both orders fill; maker posts 2× collateral / 2× leverage.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.md)
- [Code4rena report](https://code4rena.com/reports/2022-06-putty)
- Protocol source: https://github.com/code-423n4/2022-06-putty

## Fix

**Make cancel revert if the order has already been filled.** `cancel` now requires
`filledBy[orderHash] == address(0)` before it marks the order cancelled. Storage
layout and the external interface are unchanged. This is the check Putty shipped
([commit 71780c5](https://github.com/outdoteth/putty-v2/commit/71780c50d4787c18b94a1c782456a3c823c89333)):
`require(_ownerOf[uint256(orderHash)] == address(0), "Order already filled")`.
This PoC records a fill in `filledBy` rather than an ERC-721 `_ownerOf` mapping,
so the patch uses `filledBy` and the protocol's revert string.

```diff
         bytes32 orderHash = hashOrder(order);
+        require(filledBy[orderHash] == address(0), "Order already filled");
 
         // mark the order as cancelled
```

**Why it stops the exploit.** The frontrunner still fills `originalOrder` first.
`acceptCounterOffer` then calls `cancel(originalOrder)`. `filledBy` is the
frontrunner, so `cancel` reverts with `Order already filled` and `fillOrder` is
never reached for the counter order. `run()` rolls back: `filledCount` is 0,
Putty holds 0, and the maker still holds 200e18.

**Provenance.** Code4rena H-02 recommended reverting in `cancel` when the order
is already filled, with `require(_ownerOf[uint256(orderHash)] == 0)`. Putty
applied that check in [PR #2](https://github.com/outdoteth/putty-v2/pull/2)
(commit 71780c5), adding the `"Order already filled"` reason. The warden
mitigation review recorded the finding as fixed by requiring that an order
cannot be in the filled state on cancel.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.sol](patch/src/test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill.sol);
[test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill_patch.sol](test/42730-h-02-acceptcounteroffer-may-result-in-both-orders-being-fill_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: both orders filled, Putty holds 200e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Order already filled`; maker still holds 200e18, Putty holds 0, `filledCount` is 0 |
| `test_patched_cancelFillAndAcceptCounterOfferStillWork` (functionality) | PASS: unfilled cancel works, a 50e18 fill escrows, cancel after fill reverts, `acceptCounterOffer` cancels the original and fills the 80e18 counter |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed PuttyV2. "Go to the fix" stops on the `filledBy` check in `cancel`.

