# Uniswap hooks — new limit-order liquidity takes 90 of 100 accrued FEE

> **Vulnerability classes:** vuln/defi/fee-manipulation · vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope_exp.sol](test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — liquidity added in the fill block takes **90 of 100 FEE** accrued before it existed |
| **Protocol** | OpenZeppelin `LimitOrderHook` |
| **Vulnerable code** | Withdrawal pays `fees * share / liquidity` with no deposit snapshot |
| **Bug class** | JIT liquidity claims historical fees |
| **Finding** | OpenZeppelin — Uniswap Hooks v1.1.0 RC 1, April–May 2025 · id 61378 |
| **Report** | [OpenZeppelin Uniswap Hooks audit](https://blog.openzeppelin.com/openzeppelin-uniswap-hooks-v1.1.0-rc-1-audit) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.md) |
| **Status** | Reproduced as a local limit-order pot. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

An earlier LP has **10** liquidity on an order that has already accrued **100 FEE**. The attacker places **90** liquidity, crosses the tick, and withdraws.

The payout is the full fee pot times the caller's share of current liquidity. The attacker receives **90 FEE**. The earlier LP receives the remaining **10 FEE**.

The control stores the fee index at deposit. Fees accrued before the attacker arrived pay **0** to the attacker and **100 FEE** to the earlier LP.

## The vulnerable code

```solidity
// @> VULN: fees accrued before this liquidity are split by current share
payout = fees * share / liquidity;
```

## Preconditions

- The order already has **10** liquidity and **100 FEE** accrued.
- The attacker can add liquidity and fill the order in the same block.
- Withdrawal does not snapshot fees at the time liquidity was added.

## Attack walkthrough

1. Attacker places **90** liquidity. Total liquidity becomes **100**.
2. `crossTick` marks the order filled.
3. Attacker withdraws. `100 * 90 / 100 = 90 FEE`.
4. The earlier LP withdraws the remaining **10 FEE**.

Control: the attacker's paid index equals the index after the **100 FEE** accrual, so their payout is **0**. The earlier LP, whose index was 0, receives **100 FEE**.

## Diagrams

```mermaid
flowchart TD
  A["Earlier LP has 10 liquidity and 100 FEE accrued"] --> B["Attacker adds 90 liquidity"]
  B --> C["The tick is crossed in the same block"]
  C --> D["Withdraw multiplies the whole pot by current share"]
  D --> E["Attacker receives 90 FEE"]
  E --> F["Earlier LP is left with 10 FEE"]
```

## Impact

The earlier LP loses **90 FEE** of the **100 FEE** their liquidity accrued. The attacker receives that **90 FEE** after providing liquidity only for the fill.

## Remediation

Snapshot the fee index when liquidity is added, and pay only the fees accrued after that snapshot.

## Sources

- [AuditVault finding 61378](https://github.com/Auditware/AuditVault/blob/main/findings/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.md)
- [OpenZeppelin Uniswap Hooks v1.1.0 RC 1](https://blog.openzeppelin.com/openzeppelin-uniswap-hooks-v1.1.0-rc-1-audit)

### Taxonomy

- `severity/high`
- `vuln/defi/fee-manipulation` · `vuln/logic/reward-calculation`

## Fix

**Pay each LP only the fee-index growth since they joined.** `syncFees` credits a
fee-per-liquidity `feeIndex`. A first `place` checkpoints that index; an add
re-checkpoints so fees already owed stay payable over the new share. `withdraw`
pays `share * (feeIndex - paidIndex[lp]) / UNIT`. The original slots stay in place;
`feeIndex` and `paidIndex` are appended, and the external interface is unchanged.
This is the fee accounting OpenZeppelin later shipped in
[uniswap-hooks#138](https://github.com/OpenZeppelin/uniswap-hooks/pull/138): each owner
is paid only the accumulator growth since their checkpoint, and adding liquidity
re-checkpoints without forfeiting fees already owed.

```diff
 contract LimitOrder {
+    uint256 public constant UNIT = 1e18;
+
     Token public feeToken;
     uint256 public liquidity;
     uint256 public fees;
     bool public filled;
     mapping(address => uint256) public liqOf;
+    uint256 public feeIndex;
+    mapping(address => uint256) public paidIndex;
@@
         fees = amount;
+        // FIX: credit fees per unit of liquidity that earned them
+        if (liquidity != 0) feeIndex += amount * UNIT / liquidity;
     }
@@
     function place(address lp, uint256 amount) external {
         require(!filled, "filled");
+        uint256 share = liqOf[lp];
+        uint256 owed = share == 0 ? 0 : share * (feeIndex - paidIndex[lp]) / UNIT;
         liquidity += amount;
         liqOf[lp] += amount;
+        // FIX: first place checkpoints the index; an add keeps fees already owed
+        if (share == 0) paidIndex[lp] = feeIndex;
+        else paidIndex[lp] = feeIndex - owed * UNIT / liqOf[lp];
     }
@@
-        // @> VULN: fees accrued before this liquidity are split by current share
-        payout = fees * share / liquidity;
+        // FIX: pay only the fee-index growth since this LP's checkpoint
+        payout = share * (feeIndex - paidIndex[lp]) / UNIT;
```

**Why it stops the exploit.** The attacker still places 90 beside the earlier LP's 10
and fills the order. `syncFees(100 ether)` has already raised `feeIndex` to `10e18`
over the original 10 liquidity, so the attacker's first-place checkpoint equals the
current index. `withdraw` then pays `90e18 * (10e18 - 10e18) / 1e18 = 0`. The earlier
LP withdraws the full 100 FEE. `run()` requires `attackerGot == 90 ether`, so it
reverts with `"attacker did not take 90"` and the book keeps the 100 FEE.

**Provenance.** The RC1 audit recommended per-user fee snapshots. OpenZeppelin first
shipped total-pot checkpoints in [PR #77](https://github.com/OpenZeppelin/uniswap-hooks/pull/77):
`withdraw` paid `(currencyTotal - checkpoint) * share / liquidity`. On this fees-only
model that formula pays an earlier LP only a pro-rata cut of the old fees if they
withdraw first, and the later LP's subtraction underflows. PR #138 replaced those
checkpoints with fee-per-liquidity accumulators. Current `LimitOrderHook` pays
`(accFeePerLiq - feeCheckpoint) * liquidity` and, when an owner adds liquidity,
computes fees already owed and sets the checkpoint so those fees remain payable
over the new liquidity. The patch uses that form. The PoC's `LimitOrderFixed`
control still overwrites the checkpoint on every `place` and is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.sol](patch/src/test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope.sol);
[test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope_patch.sol](test/61378-accrued-limit-order-fees-can-be-stolen-openzeppelin-none-ope_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_takes_90_of_the_accrued_fees` (control, original code) | PASS: attacker withdraws 90 FEE, earlier LP withdraws 10 FEE |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `attacker did not take 90`; replayed withdrawals pay the attacker 0 and the earlier LP 100 FEE |
| `test_patched_honestWithdrawAndSharedFeesStillWork` (honest flow) | PASS: a solo LP withdraws 100 FEE; two LPs who joined before the fees split 10 / 90 |
| `test_patched_additivePlaceKeepsAccruedFees` (add after fees) | PASS: a second place of 10 still withdraws 100 FEE; `place(lp, 1)` pays 100 FEE − 1 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to
replay the same attack against the fixed `LimitOrder`. "Go to the fix" stops on the
`withdraw` payout that now returns 0 for the late liquidity.
