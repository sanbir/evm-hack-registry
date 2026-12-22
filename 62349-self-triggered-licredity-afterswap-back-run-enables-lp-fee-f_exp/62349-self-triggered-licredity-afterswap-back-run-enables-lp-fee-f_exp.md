# Licredity — self-triggered afterSwap back-run enables LP fee farming

> **Vulnerability classes:** vuln/mev/self-backrun · impact/fee-extraction · sector/dex

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f_exp.sol](test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a dominant LP around price=1 can push price just under parity, earn LP fees on both the push and the hook’s auto back-run, then recover principal near 1:1 — repeatable fee mining |
| **Protocol** | [Licredity](https://licredity.com) v1/v2 — Uniswap v4 hook (`_afterSwap`) |
| **Vulnerable code** | `Licredity::_afterSwap` back-run when `sqrtPriceX96 <= ONE` |
| **Bug class** | Self-triggered back-run that pays a second fee leg to the same LP |
| **Finding** | Cyfrin — Licredity v2.0, 2025-09 · #62349 · reporter **Immeas** |
| **Report** | [2025-09-01-cyfrin-licredity-v2.0.md](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.md) |
| **Status** | Audit finding — fixed in PR#61/#78 (swaps ending below 1 revert). Reproduced as a local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. When price hits/goes below 1, `_afterSwap` auto back-runs a reverse swap to restore parity.
2. That back-run pays swap fees to LPs.
3. A dominant LP around 1 captures nearly all fees on the push **and** the back-run.
4. Principal is recoverable near 1:1 (`exchangeFungible` / inventory).
5. **HARM:** attacker base+debt notional rises — steady economic drain.

---

## The vulnerable code

```solidity
if (sqrtPriceX96 <= ONE_SQRT_PRICE_X96) {
    // back run swap to revert the effect of the current swap, using exactOut
    IPoolManager.SwapParams memory params =
        IPoolManager.SwapParams(false, -balanceDelta.amount0(), MAX_SQRT_PRICE_X96 - 1);
    balanceDelta = poolManager.swap(poolKey, params, ""); // @> VULN: second fee leg
}
```

**Fix options:** revert swaps that would end below 1; whitelist LP below 1; skip fees when `sender == address(this)`.

---

## Root cause

The stabilization back-run is economically equivalent to a free second swap for whoever owns the active liquidity around parity. Dominant LPs double-dip fees with low directional risk.

## Preconditions

- Attacker provides most liquidity in ticks around 1.
- Can push price just under 1 with a swap.
- Hook still performs the fee-paying back-run (pre-fix).

## Attack walkthrough

1. Seed pool with price slightly above 1; attacker is ~80% of L.
2. Push base→debt (exact-out) until price ≤ 1.
3. `_afterSwap` back-runs debt→base, paying another LP fee leg.
4. Collect LP fees; notional (base+debt) is higher than before.

## Diagrams

```mermaid
flowchart LR
  P["price slightly above 1"] --> S["attacker push swap base to debt"]
  S --> U["price under 1"]
  U --> B["afterSwap back-run"]
  B --> F["LP fees on push + back-run"]
  F --> N["attacker notional up"]
```

## Impact

- Repeatable fee extraction from traders and the stabilization path.
- Drains system value whenever the attacker can steer price just under 1.
- Post-fix: swaps ending below 1 revert.

## Fix

**Revert swaps that end below parity instead of back-running them.** `_afterSwap` no longer
fires the fee-paying reverse swap; when a swap leaves the price below 1 it reverts with
`MinPriceNotMet()`, and the back-run helper is gone. Storage layout and the external interface
are unchanged. This is the fix Licredity shipped
([commit ddee552](https://github.com/Licredity/licredity-v1-core/commit/ddee552ce5c1343ed0de1630776655f5313324bb),
[PR#61](https://github.com/Licredity/licredity-v1-core/pull/61)), applied to the PoC's reduced pool.

```diff
-    /// @notice Vulnerable afterSwap — verbatim control flow from Licredity::_afterSwap.
-    function _afterSwap(address sender, bool /*zeroForOne*/, int256 amount0, int256 /*amount1*/) internal {
-        // do nothing during the back run swap
-        if (sender != address(this)) {
-            uint256 sqrtPriceX96 = price; // reduced: price stands in for sqrtPriceX96
-            uint256 ONE_SQRT_PRICE_X96 = ONE;
+    error MinPriceNotMet();
 
-            // price below 1 will result in negative interest, which is not allowed
-            // mint non-interest-bearing debt fungible to revert the effect of the current swap
-            if (sqrtPriceX96 <= ONE_SQRT_PRICE_X96) {
-                // FIX: revert swaps that would end below 1; or skip fees when sender==address(this)
-                // back run swap to revert the effect of the current swap, using exactOut to account for fees
-                // IPoolManager.SwapParams(false, -balanceDelta.amount0(), MAX_SQRT_PRICE_X96 - 1)
-                // debt -> base (zeroForOne=false), exactOut base — second LP fee leg
-                _backRunSwap(uint256(amount0 > 0 ? amount0 : -amount0)); // @> VULN: back-run pays a second LP fee leg
-            }
-        }
-    }
+    /// @notice afterSwap as Licredity fixed it (commit ddee552): no back-run swap; a swap ending below 1 reverts.
+    function _afterSwap(address, bool /*zeroForOne*/, int256, int256 /*amount1*/) internal view {
+        uint256 sqrtPriceX96 = price; // reduced: price stands in for sqrtPriceX96
+        uint256 ONE_SQRT_PRICE_X96 = ONE;
 
-    function _backRunSwap(uint256 baseOutTarget) internal {
-        // perform reverse swap as address(this): debt in, base out, pay LP fees
-        // simplified: buy back the base that was pushed in, paying fee in debt
-        uint256 baseOut = baseOutTarget;
-        if (baseOut > reserveBase / 2) baseOut = reserveBase / 2;
-        uint256 debtIn = (baseOut * price) / ONE;
-        if (debtIn == 0) debtIn = 1;
-        uint256 fee = (debtIn * FEE_BPS) / BPS;
-
-        // mint ephemeral debt fungible into the pool to fund the back-run
-        // (mirrors Licredity minting debt to the pool manager then settling)
-        debt.mint(address(this), debtIn + fee);
-        // "swap" internal: burn debt reserves path, release base
-        reserveDebt += debtIn;
-        reserveBase -= baseOut;
-        // fee to LPs in debt
-        _payFees(0, fee);
-        // price restored toward / above 1
-        price = ONE + 1; // restored to just above parity
-
-        // store amounts eligible for exchange (finding's accounting)
-        baseAmountAvailable += baseOut;
-        debtAmountOutstanding += debtIn;
-
-        // hold the base in this contract for exchangeFungible
-        // (base is already in the pool from the push leg)
+        // price below 1 will result in negative interest, which is not allowed
+        // require(sqrtPriceX96 >= ONE_SQRT_PRICE_X96, MinPriceNotMet());
+        if (sqrtPriceX96 < ONE_SQRT_PRICE_X96) revert MinPriceNotMet(); // FIX: revert instead of a fee-paying back-run
     }
```

**Why it stops the exploit.** The attack needs the push swap to end below parity so the hook
pays a second LP fee on the back-run. The 20-debt push leaves the price at about 0.981; the
patched hook reverts with `MinPriceNotMet()` at that point, which rolls back the push swap
itself. No fee leg is paid (`lpFeesBase` and `lpFeesDebt` stay 0), the price stays at 1.001 and
the attacker's base+debt notional stays at 200 (on the original code it ends about 0.055 higher,
0.047 of it from the back-run fee leg). Swaps that end at or above 1 behave as before.

**Provenance.** Cyfrin listed three options (revert swaps ending below 1, whitelist LPs below 1,
or no fees for the back-run). Licredity took the first in commit ddee552 ("fix cyfrin07"), and
Cyfrin verified it. The shipped check is `sqrtPriceX96 < ONE`, so a swap ending exactly at 1 is
still allowed; the patch keeps that. The same commit also replaced the back-run inventory in
`exchangeFungible` with a single 1:1 exchangeable amount; that change does not affect this attack
and is not ported.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.sol](patch/src/test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.sol);
[test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f_patch.sol](test/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_abuse_backswap_fees` (control, original code) | PASS: price restored to >= 1 by the back-run; attacker notional rises (profit > 0) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `MinPriceNotMet()`; no LP fees, notional stays 200, pool keeps 1000 base + 1000 debt |
| `test_patched_swapsAtOrAboveParityStillWork` (functionality) | PASS: a swap ending exactly at 1 and a debt→base swap go through, each paying one 0.0024 LP fee leg, which the LP collects |
| `test_patched_swapEndingBelowParityReverts` | PASS: a plain 2-base swap that would end below 1 reverts; price and fees unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the price check in `_afterSwap`
that reverts the push swap.

## Sources

- [AuditVault finding #62349](https://github.com/Auditware/AuditVault/blob/main/findings/62349-self-triggered-licredity-afterswap-back-run-enables-lp-fee-f.md)
- [Cyfrin Licredity v2.0 report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-09-01-cyfrin-licredity-v2.0.md)
- Vulnerable source: `Licredity/licredity-v1-core@e8ae10a` — `src/Licredity.sol` (`_afterSwap`)
- Fix: [PR#61](https://github.com/Licredity/licredity-v1-core/pull/61), [PR#78](https://github.com/Licredity/licredity-v1-core/pull/78)

### Taxonomy (AuditVault)

- `severity/high` · `sector/dex` · `sector/lending` · `platform/cyfrin` · `impact/mev/backrun`
- genome: missing-allowance · indirect-loss · backrun · frontrun-exposure
