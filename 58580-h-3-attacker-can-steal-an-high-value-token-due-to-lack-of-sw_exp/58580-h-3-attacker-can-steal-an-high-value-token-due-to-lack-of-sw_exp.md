# DODO Cross-Chain DEX — empty `swapData` skips swap and pays high-value target 1:1

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/loss-of-funds/direct-drain · vuln/logic/missing-swap-enforcement

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw_exp.sol](test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `sector/dex` · `platform/sherlock` · `access-roles` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — empty `swapData` returns the input amount without requiring `zrc20 == targetZRC20`, so depositing cheap token withdraws equal units of expensive accumulated token |
| **Protocol** | DODO Cross-Chain DEX — GatewayTransferNative (`_doMixSwap`) |
| **Vulnerable code** | `_doMixSwap`: `if (swapData.length == 0) return amount;` with no token match (GatewayTransferNative.sol#L430) |
| **Bug class** | Missing swap enforcement when tokens differ |
| **Finding** | Sherlock 2025-05-dodo-cross-chain-dex · #58580 · reporter **X0sauce** (and others) |
| **Report** | [sherlock-audit/2025-05-dodo-cross-chain-dex-judging](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.md) |
| **Status** | Audit finding — fixed in PR 33. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `_doMixSwap` short-circuits when `swapData` is empty: `return amount`.
2. No check that the deposit token equals `decoded.targetZRC20`.
3. Attacker deposits 100 AVAX.ZRC20, empty swapData, target = ETH.ARB.ZRC20.
4. Gateway pays 100 ETH.ARB.ZRC20 from accumulated balances (1:1 units, huge USD gain).
5. Fix: `require(toToken == zrc20)` on the empty-swapData path.

---

## The vulnerable code

```solidity
if (swapData.length == 0) {
    // FIX: require(toToken == zrc20, "swap required");
    return amount; // @> VULN
}
```

---

## Root cause

Empty `swapData` is a legitimate "no swap needed" path **only when** the input token already is the withdrawal token. Without that equality check, the function treats units of token A as interchangeable with units of token B — enabling economic arbitrage against the gateway's inventory whenever token prices differ.

## Preconditions

- Gateway holds high-value ZRC20 (refunds / prior ops).
- Attacker holds some cheaper ZRC20 to deposit.

## Attack walkthrough

1. Gateway holds 2000 ETH.ARB.ZRC20.
2. Attacker deposits 100 AVAX.ZRC20 with `swapData = ""` and `targetZRC20 = ETH.ARB`.
3. `_doMixSwap` returns 100 without swapping.
4. Withdraw sends 100 ETH.ARB to the attacker; 100 AVAX sits on the gateway.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 100 AVAX.Z"] --> B["_doMixSwap swapData empty"]
    B --> C["return amount 100"]
    C --> D["_withdraw 100 ETH.ARB.Z"]
    E["Gateway ETH inventory"] --> D
    D --> F["Attacker gains high-value token 1:1"]
```

## Impact

Major loss of high-value ZRC20 balances. Same class of bug also exists on `GatewayCrossChain`. Attacker profit scales with the USD price gap between deposit and target tokens.

## Fix

**Require the deposited token to be the target token when swapData is empty.** On the no-swap
path `_doMixSwap` now checks `toToken == zrc20` before returning the input amount. Only that line
changes (plus the comment on the `return`); storage layout and the external interface are the
same. This is the check DODO shipped in
[omni-chain-contracts PR #33](https://github.com/Skyewwww/omni-chain-contracts/pull/33), with
the same revert string.

```diff
         if (swapData.length == 0) {
-            // FIX: require(toToken == zrc20, "swap required");
-            return amount; // @> VULN: empty swapData returns amount without requiring toToken == zrc20 — 1:1 drain of a different high-value target
+            require(toToken == zrc20, "INVALID_TOKEN_AMOUNT: TOKEN_NOT_MATCH"); // FIX: no swap is only valid when input token == target token
+            return amount; // same token in and out: nothing to swap, 1:1 is correct
         }
         MockERC20(zrc20).approve(address(swapRouter), amount);
         return swapRouter.mixSwap(zrc20, toToken, amount);
```

**Why it stops the exploit.** The attack deposits 100 AVAX.Z with empty `swapData` and an
ETH.ARB.Z target, counting on `_doMixSwap` to hand back the amount as if it were already
ETH.ARB.Z. With the fix that path reverts with `INVALID_TOKEN_AMOUNT: TOKEN_NOT_MATCH`, because
AVAX.Z is not ETH.ARB.Z. The whole `withdrawToNativeChain` call is rolled back: the receiver gets
no ETH.ARB.Z, the gateway keeps all 2000, and the attacker's 100 AVAX.Z never leave its contract.
Withdrawing a token as itself (empty `swapData`, same token in and out) and real swaps through the
router still work.

**Provenance.** Sherlock lists PR #33 (commit `727f3c0`, "fix validate swap token and amount") as
the fix for this finding. In `GatewayTransferNative.onCall` and `withdrawToNativeChain` it moves the
empty-`swapData` branch out of `_doMixSwap` into the callers and adds
`require(zrc20 == decoded.targetZRC20, "INVALID_TOKEN_AMOUNT: TOKEN_NOT_MATCH")` there, which is
also the auditor's recommended mitigation. The reduction keeps that branch inside `_doMixSwap`
(where `toToken` is `decoded.targetZRC20`), so the same check goes there. The PR's other changes
(matching `params.fromToken`/`toToken`/`fromTokenAmount` on the swap path, and the same fix in
`GatewayCrossChain` and `GatewaySend`) touch code this reduction does not model and are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.sol](patch/src/test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.sol);
[test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw_patch.sol](test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_emptySwapDrainsHighValue` (control, original code) | PASS: receiver gets 100 ETH.ARB.Z, gateway drops to 1900, 100 AVAX.Z parked on it |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_TOKEN_AMOUNT: TOKEN_NOT_MATCH`; gateway keeps 2000 ETH.ARB.Z, receiver gets 0, attacker keeps its 100 AVAX.Z |
| `test_patched_sameTokenWithdrawWithoutSwap` (no-swap path) | PASS: 10 ETH.ARB.Z in with empty `swapData` pays 10 ETH.ARB.Z out, gateway inventory unchanged |
| `test_patched_swapPathStillWorks` (swap path) | PASS: 10 AVAX.Z swapped through the router for 10 ETH.ARB.Z, gateway inventory unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the token check that now reverts.

## Sources

- [AuditVault finding #58580](https://github.com/Auditware/AuditVault/blob/main/findings/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.md)
- [Sherlock judging issue #416](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex-judging/issues/416)
- Reduced source: [sherlock-audit/2025-05-dodo-cross-chain-dex @ d4834a4](https://github.com/sherlock-audit/2025-05-dodo-cross-chain-dex/blob/d4834a468f7dad56b007b4450397289d4f767757/omni-chain-contracts/contracts/GatewayTransferNative.sol#L430) — `GatewayTransferNative._doMixSwap`
