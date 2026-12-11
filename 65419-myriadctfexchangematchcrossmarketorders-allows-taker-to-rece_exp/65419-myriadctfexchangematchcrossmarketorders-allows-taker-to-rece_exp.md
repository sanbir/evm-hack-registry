# Myriad CLOB — free YES tokens when cross-market `priceSum > ONE`

> **Vulnerability classes:** wrong-condition · direct-drain · locked-funds

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_exp.sol](test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.md -->
<!-- date: 2026-03 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `sector/lending` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `impact/loss-of-funds/direct-drain` · `impact/loss-of-funds/locked-funds` · genome: `wrong-condition` · `direct-drain` · `locked-funds`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — taker receives YES for free; surplus collateral stuck forever |
| **Protocol** | [Myriad / Polkamarkets CLOB](https://github.com/Polkamarkets/polkamarkets-js) |
| **Vulnerable code** | `MyriadCTFExchange.matchCrossMarketOrders` |
| **Bug class** | `priceSum >= ONE` allows overpay; taker notional clamped to 0 |
| **Finding** | Cyfrin Myriad CLOB v2.0, 2026-03-13 · #65419 · Kiki |
| **Report** | [Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-13-cyfrin-myriad-clob-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.md) |
| **Status** | Fixed in `c820bcf` / `d4300b9` |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Cross-market match requires only `priceSum >= ONE`, not equality.
2. Maker notionals sum with round-down; taker pays `max(0, fill - notionalSoFar)`.
3. When `priceSum > ONE`, makers overpay and taker notional becomes 0.
4. Taker still receives full `fillAmount` YES tokens.
5. Surplus collateral remains on the exchange with no withdraw path.

---

## The vulnerable code

```solidity
require(priceSum >= ONE, "price sum < 1"); // @> VULN
notional = notionalSoFar >= fillAmount ? 0 : fillAmount - notionalSoFar; // @> VULN
```

**Fix:** each buyer pays their price; route surplus to treasury/feeModule; prefer `priceSum == ONE`.

---

## Root cause

Remainder-based taker notional assumes maker notionals never exceed fill. That holds for `priceSum == ONE` (modulo dust) but fails when operators pass a higher sum.

---

## Preconditions

- Operator (or attacker with operator role) matches orders with `priceSum > ONE`.
- Makers have approved collateral.

---

## Attack walkthrough

1. Build three buy orders priced 0.60 + 0.60 + 0.10 = 1.30.
2. Match with `fillAmount = 100`.
3. Makers pay 60 + 60 = 120; taker pays 0.
4. All three receive 100 YES; 20 collateral stuck on exchange.

---

## Diagrams

```mermaid
flowchart LR
    PS["priceSum 1.30 > ONE"] --> M["makers pay 120"]
    M --> T["taker notional 0"]
    T --> Y["taker gets 100 YES free"]
    M --> S["20 collateral stuck"]
```

---

## Impact

Taker steals value from overpaying makers; surplus is locked until an upgrade/recovery path.

---

## Fix

**Charge the taker its own price and send the surplus to the fee module.** In
`matchCrossMarketOrders` the taker's notional is now `fillAmount * price / ONE`, the same formula
as every maker's, topped up to `fillAmount` only when rounded-down notionals leave the total
short. Whatever is collected above `fillAmount` goes to the fee module instead of staying on the
exchange. The `priceSum >= ONE` guard, the storage layout, the constructor and the interface are
unchanged. This is the fix Myriad shipped in
[polkamarkets-js `d4300b9`](https://github.com/Polkamarkets/polkamarkets-js/commit/d4300b9a00105c8612e6011689a6e74db36cd33d)
and [`c820bcf`](https://github.com/Polkamarkets/polkamarkets-js/commit/c820bcfbd28347c161529e0d89fab11eff9ee87f).

```diff
         // MyriadCTFExchange.sol:252
-        require(priceSum >= ONE, "price sum < 1"); // @> VULN: allows priceSum > ONE (should be == ONE)
+        require(priceSum >= ONE, "price sum < 1"); // kept as shipped: any overage above ONE is now sent to the fee module
 
         uint256 notionalSoFar;
         for (uint256 i = 0; i < orders.length - 1; i++) {
@@
         // MyriadCTFExchange.sol:263-264
-        uint256 notional = notionalSoFar >= fillAmount ? 0 : fillAmount - notionalSoFar; // @> VULN: when priceSum>ONE makers overpay → taker pays 0
-        // FIX: each buyer pays fillAmount * price / ONE; route surplus to treasury/feeModule
+        uint256 notional = fillAmount * orders[orders.length - 1].price / ONE; // FIX: the taker pays its own price, like every maker
+        if (notionalSoFar + notional < fillAmount) notional = fillAmount - notionalSoFar; // FIX: top up only the rounding dust
 
         Order memory taker = orders[orders.length - 1];
         if (notional > 0) {
@@
-        // Send fillAmount to adapter sink; surplus remains stuck on exchange
+        // Send fillAmount to adapter sink
         if (collateral.balanceOf(address(this)) >= fillAmount) {
             collateral.transfer(address(0xAdA9), fillAmount);
         }
+        // FIX: the surplus (priceSum > ONE overage) goes to the fee module sink instead of staying on the exchange
+        uint256 surplus = notionalSoFar + notional - fillAmount;
+        if (surplus > 0) collateral.transfer(address(0xFEE), surplus);
     }
```

**Why it stops the exploit.** The attack relies on the taker's share being computed as the
remainder `max(0, fillAmount - notionalSoFar)`: with prices 0.60 + 0.60 + 0.10 the makers pay
60 + 60 = 120 and the taker's remainder is 0. With the fix the taker pays its own
100 × 0.10 = 10 WCOL for its 100 YES, the adapter still gets 100, and the 130 − 100 = 30 surplus
is sent to the fee module, so the exchange keeps nothing. The PoC's own check that the taker paid
0 (`require(charliePaid == 0)`) reverts with `taker should pay zero` and the whole run is rolled
back. Completing the same 1.30 match on the patched code (without the PoC's checks): Alice and Bob
pay 60 each, Charlie pays 10, the fee module receives 30 and the exchange holds 0.

**Provenance.** Myriad's fix, verified by Cyfrin, in two commits:
[`d4300b9`](https://github.com/Polkamarkets/polkamarkets-js/commit/d4300b9a00105c8612e6011689a6e74db36cd33d)
("surplus fee handling") makes every order pay `fillAmount * price / ONE` and sends
`totalNotional - fillAmount` to the `feeModule` together with the fees;
[`c820bcf`](https://github.com/Polkamarkets/polkamarkets-js/commit/c820bcfbd28347c161529e0d89fab11eff9ee87f)
("notional rounding fix") tops the taker up to `fillAmount` when the rounded-down notionals fall
short. Both keep `require(priceSum >= ONE)`: the note under the vulnerable code above says to
prefer `priceSum == ONE`, but the shipped fix makes an overage harmless instead of rejecting it.
The PoC's exchange has no fee module and no fees, so the surplus goes to a fixed fee-module address (`0xFEE`), the way the PoC
already models the adapter as `0xAdA9`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.sol](patch/src/test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.sol);
[test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_patch.sol](test/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: taker pays 0, receives 100 YES; 20 WCOL stuck on the exchange |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `taker should pay zero`; no YES minted, exchange holds 0 |
| `test_patched_takerPaysAndSurplusToFeeModule` (same 1.30 match completed) | PASS: taker pays 10 for 100 YES, makers 60 each, adapter 100, fee module 30, exchange 0 |
| `test_patched_exactPriceSumRoundingStillWorks` (functionality) | PASS: prices summing to exactly `ONE` with rounded-down notionals: the taker tops up the 1 wei of dust, buyers fund exactly `fillAmount`, no surplus, all three get their YES |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed exchange. "Go to the fix" stops on the line where the taker's
notional is now its own 100 × 0.10 = 10.

---

## Sources

- [AuditVault finding #65419](https://github.com/Auditware/AuditVault/blob/main/findings/65419-myriadctfexchangematchcrossmarketorders-allows-taker-to-rece.md)
- [Cyfrin Myriad CLOB v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-03-13-cyfrin-myriad-clob-v2.0.md)
- Fix: [polkamarkets-js@c820bcf](https://github.com/Polkamarkets/polkamarkets-js/commit/c820bcfbd28347c161529e0d89fab11eff9ee87f)
