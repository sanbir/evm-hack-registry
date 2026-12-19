# Tapioca DAO — BalancerStrategy _withdraw scales WETH as BPT

> **Vulnerability classes:** vuln/wrong-condition · vuln/direct-drain · vuln/fot-slippage

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.sol](test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — full WETH withdraw reverts after under-exiting the Balancer pool (`BalancerStrategy: not enough`) |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `BalancerStrategy._withdraw` scales amount by `pricePerShare` then uses it as type-2 exact tokens out |
| **Bug class** | Unit mismatch / wrong exit kind argument |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27530 · reporter **carrotsmuggler** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.md) |
| **Status** | Confirmed (dup #51) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `_withdraw` converts desired WETH → BPT-like figure via `getRate`.
2. `_vaultWithdraw` encodes type-2 exact-tokens-out with that figure as minAmountsOut.
3. Vault pays only the scaled amount → require balance fails → withdraw DoS.

## The vulnerable code

```solidity
uint256 toWithdraw = (((amount - queued) * (10 ** decimals)) / pricePerShare);
// @> VULN: scaled value used as exact WETH out
_vaultWithdraw(toWithdraw);
```

**Fix:** pass unscaled WETH amount for exact-tokens-out, or convert correctly for exact-BPT-in.

## Root cause

Type-2 Balancer exits withdraw *exactly* `minAmountsOut`, not “at least this much after BPT math.” Scaling by pricePerShare underpays WETH.

## Attack walkthrough

1. Strategy holds ample BPT, rate = 2e18.
2. User requests 1000 WETH withdraw.
3. Vault exits only 500 WETH → `not enough` revert; BPT remains stuck for full exit.

## Diagrams

```mermaid
flowchart TD
  A["User wants amount WETH"] --> B["toWithdraw = amount * 1e18 / rate"]
  B --> C["type-2 exit minAmountsOut = toWithdraw"]
  C --> D["Vault pays only toWithdraw WETH"]
  D --> E["require amount <= balance reverts"]
```

## Impact

Withdrawal liveness failure for Balancer strategy deposits — funds effectively frozen for full-size exits when idle buffer is insufficient.

## Taxonomy

- genome: wrong-condition, direct-drain, access-roles, fot-slippage
- sector: dex, governance, liquid-staking, vault
- severity: high
- platform: code4rena

## Fix

**Pass the unscaled WETH deficit to the type-2 exit.** `_withdraw` now sets `toWithdraw` to `amount - queued` and passes that to `_vaultWithdraw`. The storage layout and the external `withdraw` interface are unchanged. The idle-buffer path (`amount <= queued`) is unchanged.

```diff
-    /// @dev Verbatim reduction of the blamed _withdraw scaling + vault exit.
+    /// @dev Type-2 exit is sized in WETH. The deficit is not scaled into BPT.
     function _withdraw(uint256 amount) internal {
         if (amount > queued) {
-            uint256 pricePerShare = pool.getRate();
-            uint256 decimals = pool.decimals();
-            // @> VULN: scales WETH amount DOWN by pricePerShare, then treats
-            // the result as exact minAmountsOut of WETH (type-2 exit).
-            // FIX: pass (amount - queued) without scaling (or convert properly
-            // to BPT for a type-1 exact-BPT-in exit).
-            uint256 toWithdraw = (((amount - queued) * (10 ** decimals)) / pricePerShare);
+            // FIX: pass the unscaled WETH deficit. pricePerShare would turn it into BPT.
+            uint256 toWithdraw = amount - queued;

             _vaultWithdraw(toWithdraw);
         }
```

**Why it stops the exploit.** The run asks for 1000 WETH with `getRate` at 2e18 and no idle WETH. The old formula requested `(1000 ether * 1e18) / 2e18 = 500 ether`, the vault paid 500, and `require(amount <= balance)` reverted with `BalancerStrategy: not enough`. The patched exit requests 1000 WETH. `withdraw` returns, so `require(withdrawReverted, "harm: withdraw must revert (insufficient)")` reverts and the exit is rolled back: the strategy still holds 10000 BPT and 0 WETH. Calling `withdraw(1000 ether)` after that credits 1000 WETH and burns 1000 BPT.

**Provenance.** Code4rena H-40 ([issue 978](https://github.com/code-423n4/2023-07-tapioca-findings/issues/978)) recommends passing the amount without scaling it by `pricePerShare`. [Issue 964](https://github.com/code-423n4/2023-07-tapioca-findings/issues/964) says to pass the wrapped-native amount rather than a BPT amount. Tapioca confirmed the bug on duplicate [issue 51](https://github.com/code-423n4/2023-07-tapioca-findings/issues/51). That issue's sample diff multiplies by `10 ** decimals` and only drops the division, which would request `1e18` times too much; this patch passes `amount - queued`. No post-audit `BalancerStrategy` source was found (the audit repo at `05ba7108` returns 404).

**Verified with Foundry.** The patched copy is
[patch/src/test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.sol](patch/src/test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.sol);
[test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to_patch.sol](test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to_patch.sol)
runs the same `Exploit` against it. The control is the original test.

```bash
cd 27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_withdraw_reverts_insufficient` (control, original code) | PASS: `withdraw` reverts, the strategy still holds its BPT, and its WETH stays below 1000 ether |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: withdraw must revert (insufficient)`; BPT stays 10000 ether and WETH stays 0; a direct `withdraw(1000 ether)` then credits 1000 ether and burns 1000 BPT |
| `test_patched_withdrawPaysRequestedWeth` (functionality) | PASS: a 1000 ether withdraw credits 1000 ether and burns 1000 BPT at rates 1e18, 2e18 and 4e18; 400 ether of idle WETH covers a 400 ether withdraw with no BPT burned; 200 idle plus an 800 deficit credits 1000 ether and burns 800 BPT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed strategy. "Go to the fix" stops on `toWithdraw = amount - queued`.

## Sources

- [AuditVault finding #27530](https://github.com/Auditware/AuditVault/blob/main/findings/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from Tapioca BalancerStrategy._withdraw / _vaultWithdraw
