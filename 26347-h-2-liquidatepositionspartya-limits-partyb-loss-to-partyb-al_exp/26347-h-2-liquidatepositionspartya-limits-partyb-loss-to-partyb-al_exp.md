# Capping each partyB loss at the current balance turns a 40 credit into a 1,000 withdrawal

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/liquidation-logic
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al.md -->
<!-- date: 2023-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | PartyB withdraws 1,000 of other users' cash. The fair net of the two positions is 40, so 960 is taken |
| **Vulnerable contract** | `PartyBBook26347.liquidate` (reduction of `LiquidationFacetImpl.liquidatePositionsPartyA`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Each partyB loss is capped by partyB's allocated balance at that moment, so loss-then-profit drops the loss |

## TL;DR

PartyB has a -960 position and a +1,000 position, and an allocated balance of 0. Liquidating the loss first deducts `min(960, 0) = 0`. Liquidating the profit then adds 1,000. PartyB withdraws 1,000. Netting both positions before applying them leaves 40, and 960 of the 1,000 reserve stays in the book. The numbers are the ones in the Sherlock report.

## Background

Sherlock 2023-08 SYMMIO, `LiquidationFacetImpl.sol` around lines 163-166. `amountToDeduct` is the minimum of the position loss and partyB's current allocated balance, and that minimum is what gets subtracted. The order of the positions changes the result. Profit first would credit the balance and the later loss would be fully deductible. Loss first forgives the loss and then books the profit in full. PartyB can already have deallocated down to 0 because the net uPnL is small. The report's worked example is upnl -960 and +1,000, allocated 0, final balance 1,000 instead of less than 60.

## The vulnerable code

```solidity
uint256 amountToDeduct = amount < bal ? amount : bal;
allocated -= int256(amountToDeduct);
// @> VULN: the loss is capped by partyB's current allocated balance, so a loss that lands before a profit is dropped.
lastDeducted = amountToDeduct;
```

## Root cause

The cap is applied per position against a balance the same liquidation is about to change. A loss that arrives while the balance is 0 disappears. A later profit does not look back at it.

## Preconditions

- PartyB has one position at -960 and another at +1,000, and allocated balance 0.
- PartyA's liquidation processes the loss first.
- The book holds 1,000 of other users' cash, which is what the inflated balance can withdraw.

## Attack walkthrough

1. The loss deducts 0 ([output.txt:9](output.txt)).
2. After the profit, partyB's balance is 1,000 ([output.txt:11](output.txt)).
3. PartyB withdraws 1,000 ([output.txt:13](output.txt)).
4. Control nets the two positions. The fair balance is 40 ([output.txt:15](output.txt)).
5. The control book keeps 960 ([output.txt:17](output.txt)). The extra taken on the vulnerable path is 960 ([output.txt:19](output.txt)).
6. `[PASS]` ([output.txt:6](output.txt)).

## Diagrams

```mermaid
flowchart TD
    loss["Liquidate the -960 position while allocated is 0"] --> zero["The cap deducts 0"]
    zero --> profit["Add the +1000 profit in full"]
    profit --> withdraw["PartyB withdraws 1000 of other users cash"]
    withdraw --> ctrl["Control nets both positions and pays 40, leaving 960"]
```

## Impact

Other users' cash backs a credit the protocol did not receive funds for. PartyB is paid 1,000 instead of 40. The 960 difference is the insolvency the report describes: the book owes more than it holds, and the last withdrawers are the ones who cannot leave.

## Remediation

Sum the signed PnL of every position for a partyB, then apply that one net to the allocated balance. Do not cap each loss against the balance left by the previous position in the same liquidation.

## Fix

**Settle partyB's positions as one net before capping the loss.** `liquidate` adds each position's signed upnl to `settlement`. `withdraw` applies that one net: a positive net is credited, and a negative net is deducted up to the allocated balance. `settlement` is appended after `lastDeducted`. The `liquidate` and `withdraw` signatures are unchanged. When a loss is larger than the allocated balance, `withdraw` returns 0 and leaves the unpaid remainder in `settlement`, so a later `liquidate` still nets against it.

```diff
     int256 public allocated;
     uint256 public lastDeducted;
+    int256 public settlement;

     function liquidate(int256 upnl) external {
         if (upnl < 0) {
             uint256 amount = uint256(-upnl);
-            uint256 bal = allocated > 0 ? uint256(allocated) : 0;
-            uint256 amountToDeduct = amount < bal ? amount : bal;
-            allocated -= int256(amountToDeduct);
-            // @> VULN: the loss is capped by partyB's current allocated balance, so a loss that lands before a profit is dropped.
-            lastDeducted = amountToDeduct;
+            settlement -= int256(amount); // FIX: book the full loss; the cap applies to the net in withdraw
+            lastDeducted = amount;
         } else {
-            allocated += upnl;
+            settlement += upnl;
         }
     }

     function withdraw(address to) external returns (uint256 paid) {
-        require(allocated > 0, "zero");
+        if (settlement > 0) {
+            allocated += settlement;
+            settlement = 0;
+        } else if (settlement < 0) {
+            uint256 amount = uint256(-settlement);
+            uint256 bal = allocated > 0 ? uint256(allocated) : 0;
+            uint256 amountToDeduct = amount < bal ? amount : bal;
+            allocated -= int256(amountToDeduct);
+            lastDeducted = amountToDeduct;
+            settlement = -int256(amount - amountToDeduct);
+        }
+        if (allocated <= 0) return 0;
         paid = uint256(allocated);
         allocated = 0;
         cash.transfer(to, paid);
```

**Why it stops the exploit.** The run liquidates -960 while the allocated balance is 0, then liquidates +1000. The 960 is booked (`lastDeducted` is 960) and the settlement net is +40. `withdraw` transfers 40, and 960 remains in the book. `require(deducted == 0, "deducted")` fails. The revert rolls the 40 transfer back, and the exploit's pulled amount stays 0.

**Provenance.** This is the settlement [SYMMIO shipped in symmio-core#36](https://github.com/SYMM-IO/symmio-core/pull/36). `liquidatePositionsPartyA` sums each position's signed PnL into `settlementStates[partyA][partyB].amount`, and `settlePartyALiquidation` applies that net, capping a net loss at the allocated balance. Commit `0e99564` corrects the profit/loss sign of that sum. This reduction has no quote batch and no CVA, so `liquidate` is the accumulator and `withdraw` is the settlement. The audit recommendation was the same netting. The rest of the pull request (the dispute flow, liquidation types, and CVA) is outside this bug.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al.sol](patch/src/test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al.sol);
[test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al_patch.sol](test/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_inflated_balance` (control, original code) | PASS: deducted 0, pulled 1000e18, fair 40e18, control book keeps 960e18, extra taken 960e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deducted`; pulled stays 0. A withdraw between -960 and +1000 pays 0, the unpaid 960 stays in settlement, and the later withdraw pays 40e18 and leaves 960e18 |
| `test_patched_netSettlementPaysFairBalance` (functionality) | PASS: loss-then-profit and profit-then-loss both pay 40e18 and leave 960e18; a lone profit pays 1000e18 |
| `test_patched_netLossCappedAtAllocatedBalance` (functionality) | PASS: a 960 loss against 0 pays 0, leaves the 960 in settlement, and keeps 1000e18; a 250 loss against a 100e18 credit deducts 100e18, leaves 150e18 unpaid, and pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed book. "Go to the fix" stops on the settlement subtraction that books the full 960 loss.

## How to reproduce

```bash
cd 26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al_exp
forge test -vv
```

## Sources

- AuditVault finding: [26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al](https://github.com/Auditware/AuditVault/blob/main/findings/26347-h-2-liquidatepositionspartya-limits-partyb-loss-to-partyb-al.md)
- Sherlock, SYMMIO symmetrical update, August 2023, issue 6. `LiquidationFacetImpl.sol` lines 163-166.
