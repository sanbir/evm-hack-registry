# Notional — malicious treasury manager can burn treasury tokens via makerFee

> **Vulnerability classes:** fee-calculation · direct-drain · fot-slippage · treasury-multisig

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_exp.sol](test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.md -->
<!-- date: 2022-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — manager signs 0x order with makerFee = proceeds; treasury loses assets for free** |
| **Protocol** | Notional |
| **Vulnerable code** | `EIP1271Wallet` |
| **Bug class** | fee-calculation |
| **Finding** | Code4rena — Notional, 2022-01 · #24657 · reporter **leastwood / shw** |
| **Report** | [code4rena.com/reports/2022-01-notional](https://code4rena.com/reports/2022-01-notional) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. Treasury manager signs 0x orders to sell harvested COMP for WETH.
2. _validateOrder never requires makerFee == 0 and takerFee == 0.
3. Malicious manager sets makerFee = full WETH proceeds to itself.
4. Treasury COMP leaves; manager keeps COMP + WETH; treasury nets 0.

---

## The vulnerable code

See `test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.sol` — the `@> VULN` marker is on the blamed line (line 155 in the synthetic).

## Root cause

Missing zero-fee checks in EIP1271Wallet._validateOrder.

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

Treasury assets burned/donated to the manager at no cost to the taker path.

## Fix

**Reject orders whose makerFee or takerFee is not zero.** `_validateOrder` now requires `makerFee == 0` and `takerFee == 0` immediately after the taker-token check. Storage layout and the external functions are unchanged. The lines that added the two fees and discarded the sum are removed. This is the fix Notional shipped ([staked-note commit dcab4a1](https://github.com/notional-finance/staked-note/commit/dcab4a16cd9f4610796b54a270a71fa05ac8475d)).

```diff
     /// @notice Verbatim-shape _validateOrder from EIP1271Wallet.sol#L147-L188.
-    ///         Does NOT check makerFee/takerFee == 0 (the bug).
+    ///         Requires makerFee == 0 and takerFee == 0.
     function _validateOrder(Order memory order) private view {

         // TakerToken (proceeds) should always be WETH
         require(takerToken == address(WETH), "taker token must be WETH");
+
+        // No fees allowed
+        require(order.makerFee == 0, "maker fee must be 0");
+        require(order.takerFee == 0, "taker fee must be 0");

         address priceOracle = priceOracles[makerToken];

         require(makerPrice >= priceFloor, "slippage is too high");
-
-        // FIX: require(order.makerFee == 0 && order.takerFee == 0, "fees must be zero");
-        // Malicious manager sets makerFee == amount maker receives so treasury nets 0.
-        // Touch fees without requiring them zero (documents the missing check as executed):
-        uint256 uncheckedFees = order.makerFee + order.takerFee; // @> VULN: fees never required to be 0
-        uncheckedFees;
     }
```

**Why it stops the exploit.** `run()` calls `validateOrder` with `makerFee` set to 50e18, the full WETH proceeds. That require reverts with `maker fee must be 0` before `fillOrder`, so the treasury still holds 100 COMP and 0 WETH, and the manager still holds 50 WETH and 0 COMP. A zero-fee order still fills: the treasury receives 50 WETH for its 100 COMP.

**Provenance.** Notional confirmed the Code4rena recommendation and shipped two requires in `EIP1271Wallet._validateOrder` ([dcab4a1](https://github.com/notional-finance/staked-note/commit/dcab4a16cd9f4610796b54a270a71fa05ac8475d)), with the strings `maker fee must be 0` and `taker fee must be 0`, placed after the taker-token check. The finding's sample was one combined require. The synthetic order already stores `makerFee` and `takerFee`, so this patch does not add the production decoder offsets from that commit.

**Verified with Foundry.** The patched copy is [patch/src/test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.sol](patch/src/test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.sol). [test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_patch.sol](test/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_patch.sol) runs the same `Exploit` against it.

```bash
cd 24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: treasury COMP 0 and WETH 0; manager holds 50 WETH and 100 COMP |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `maker fee must be 0`; treasury keeps 100 COMP and 0 WETH; manager holds 50 WETH and 0 COMP |
| `test_patched_zeroFeeSwapPaysTreasury` (functionality) | PASS: `takerFee` of 1 reverts with `taker fee must be 0` and moves nothing; a zero-fee order pays the treasury 50 WETH for 100 COMP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed wallet. "Go to the fix" stops on the `makerFee` require that reverts.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/24657-h-03-a-malicious-treasury-manager-can-burn-treasury-tokens-b.md)
- [Code4rena report](https://code4rena.com/reports/2022-01-notional)
- Protocol source: https://github.com/code-423n4/2022-01-notional
