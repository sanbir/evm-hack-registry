# Fluid DEX v2: `_processNormalSupplyAction` permits an uncapped withdrawal

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable withdraw branch of `_processNormalSupplyAction` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2026-01-fluid-dex-v2-judging/issues/610 -->

## Root cause

In [`fluid-contracts/contracts/protocols/moneyMarket/core/operateModule/helpers.sol`](https://github.com/sherlock-audit/2026-01-fluid-dex-v2/blob/main/fluid-contracts/contracts/protocols/moneyMarket/core/operateModule/helpers.sol#L459), the withdraw branch of `_processNormalSupplyAction` caps `withdrawAmountRaw_` to the user's `tokenRawSupply_` — but only for the position-storage update and health-factor check. It never re-caps `supplyAmount_`, the value it hands to `LIQUIDITY.operate` at the end of the branch. The vulnerable lines, reproduced verbatim:

```solidity
} else {
    withdrawAmountRaw_ = (((uint256(-supplyAmount_) * LC.EXCHANGE_PRICES_PRECISION) + 1) / supplyExchangePrice_) + 1; // rounded up so protocol is on the winning side
@>  if (withdrawAmountRaw_ > tokenRawSupply_) withdrawAmountRaw_ = tokenRawSupply_; // added this check for safety
}
// ...
// Give the withdraw to the user  ── supplyAmount_ is NOT capped, unlike withdrawAmountRaw_
LIQUIDITY.operate(token_, supplyAmount_, 0, to_, address(0), abi.encode(MONEY_MARKET_IDENTIFIER, NORMAL_WITHDRAW_ACTION_IDENTIFIER));
```

`withdrawAmountRaw_` (raw units, used to decrement the stored position) is clamped to what the user actually supplied, so the storage update and health factor stay consistent. But `supplyAmount_` (the token amount transferred out) is passed to `LIQUIDITY.operate` unchanged — so the protocol pays out the full requested amount regardless of the position size.

## Why it's exploitable here

Following the finding's worked example with `supplyExchangePrice = 1e12`:

1. The attacker supplies a dust amount (`1e6`). The position's `tokenRawSupply_` becomes `~999998`.
2. The attacker calls withdraw with `supplyAmount_ = -1000e18`. `withdrawAmountRaw_` is computed as a huge number and capped down to `999998` (for storage), so the position update looks fine.
3. `supplyAmount_` stays `-1000e18`. `LIQUIDITY.operate` transfers the full `1000e18` to the attacker.
4. The attacker supplied `1e6` and withdrew `1000e18` — a direct drain of honest depositors' liquidity.

## Attack path

```mermaid
flowchart TD
  S0["Supply a dust amount"]
  S1["Enter withdraw()"]
  S2["Load tracked supply"]
  S3["Read exchange price"]
  S4["Compute uncapped raw withdraw"]
  H["Pay out uncapped 1000e18 — reserve drained"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L135** — Supply a dust amount: Attacker supplies 1e6 via `supply()`, so the position's `tokenRawSupply_` becomes ~999998.
2. **L148** — Enter withdraw(): `withdraw(-1000e18, to_)` requests roughly a million times more than was supplied.
3. **L150** — Load tracked supply: Reads `tokenRawSupply_` (~999998) — the only bound the branch will enforce.
4. **L153** — Read exchange price: `_getExchangePrices` returns `supplyExchangePrice_ = 1e12`, matching the finding's worked example.
5. **L165** — Compute uncapped raw withdraw: Root cause: `withdrawAmountRaw_` is derived from 1000e18; the next line (`@>`) caps only this raw value for storage/health — `supplyAmount_` is never re-capped.
6. **L177** — Pay out uncapped supplyAmount_: `LIQUIDITY.operate` transfers the full uncapped 1000e18 to the attacker, draining honest depositors' reserve.

## Fix

**Re-cap the paid-out supplyAmount_ when the raw withdraw amount is capped.** When the requested
amount exceeds the position, the withdraw branch now also recomputes `supplyAmount_`, the amount
`LIQUIDITY.operate` pays out, from the capped raw supply, using the same rounded-down formula as
the withdraw-all branch. Nothing else changes: no new state, same interface, and partial
withdrawals within the position are untouched.

```diff
         } else {
             withdrawAmountRaw_ = (((uint256(-supplyAmount_) * LC.EXCHANGE_PRICES_PRECISION) + 1) / supplyExchangePrice_) + 1; // rounded up so protocol is on the winning side
-            if (withdrawAmountRaw_ > tokenRawSupply_) withdrawAmountRaw_ = tokenRawSupply_; // @> VULN: caps withdrawAmountRaw_ (used only for storage/health) but never re-caps supplyAmount_, the value actually transferred below
+            if (withdrawAmountRaw_ > tokenRawSupply_) {
+                withdrawAmountRaw_ = tokenRawSupply_; // added this check for safety
+                // FIX: re-derive the paid-out amount from the capped raw supply, as the withdraw-all branch does
+                uint256 withdrawAmount_ = ((tokenRawSupply_ * supplyExchangePrice_) - 1) / LC.EXCHANGE_PRICES_PRECISION;
+                if (withdrawAmount_ > 0) withdrawAmount_ -= 1;
+                supplyAmount_ = -int256(withdrawAmount_); // FIX: LIQUIDITY.operate now pays at most the position's value
+            }
         }
```

**Why it stops the exploit.** The attack relies on the cap touching only `withdrawAmountRaw_`, so
the position is emptied in storage while `LIQUIDITY.operate` still pays the full request. With the
fix, the 1000e18 request is capped to the position's raw supply of 999998, and `supplyAmount_`
becomes -999996, i.e. (999998e12 - 1) / 1e12 - 1. The attacker gets back 999996 for the 1e6
supplied instead of 1000e18. In the PoC's run the reserve ends 4 wei larger than before the attack,
so the exploit's own `reserveBefore - reserveAfter` bookkeeping underflows (Panic 0x11) and the
whole run reverts; the honest depositors' 2000e18 stays in the reserve.

**Provenance.** This is the Recommended Mitigation of the Sherlock finding
([issue 610](https://github.com/sherlock-audit/2026-01-fluid-dex-v2-judging/issues/610)), applied
verbatim. No fix commit from Fluid could be found: the judging issue is not publicly readable, the
published report mirrors have no fix log, and Fluid's public contracts repository does not contain
the money-market module. The capped line keeps the comment of the audited source. As in the
withdraw-all branch, the recomputation underflows for a position with zero raw supply, so an
empty position cannot withdraw at all.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal.sol](patch/src/test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal.sol);
[test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal_patch.sol](test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_uncappedWithdrawal_drainsReserve` (control, original code) | PASS: supplied 1e6, withdrew 1000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic 0x11, reserve keeps 2000e18; the same supply and over-ask outside the exploit pays 999996, position emptied |
| `test_patched_partialAndFullWithdrawStillWork` (functionality) | PASS: a 40e18 partial withdraw pays exactly 40e18; an over-ask pays the rest of the position (Alice 99999999999999999995 of 100e18 total); withdraw-all returns 49999999999999999996 of 50e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed money market. "Go to the fix" stops on the line that re-caps
`supplyAmount_`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **supply 1e6, withdraw the full uncapped 1000e18, draining the reserve**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
