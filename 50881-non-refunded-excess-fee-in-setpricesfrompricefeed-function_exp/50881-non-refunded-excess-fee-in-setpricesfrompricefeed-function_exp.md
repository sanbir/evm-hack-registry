# NLX — non-refunded excess fee in `_setPricesFromPriceFeeds`

> **Vulnerability classes:** vuln/fee/missing-refund · vuln/oracle/pyth-update · genome: fee-calculation · direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function_exp.sol](test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.md -->
<!-- date: 2024-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/halborn` · `has/github` · `has/poc` · `severity/high` · `sector/oracle` · genome: `fee-calculation` · `direct-drain` · `pyth-oracle-completeness`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any caller that overpays the Pyth update fee permanently loses the excess ETH; it is trapped on the oracle module |
| **Protocol** | [NLX / CoreDAO](https://www.halborn.com/audits/coredao/nlx) — price-feed oracle module |
| **Vulnerable code** | `_setPricesFromPriceFeeds` — forwards only `updateFee` to Pyth, never refunds `msg.value - updateFee` |
| **Bug class** | Missing refund of excess native fee |
| **Finding** | Halborn — CoreDAO NLX · #50881 |
| **Report** | [halborn.com/audits/coredao/nlx](https://www.halborn.com/audits/coredao/nlx) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.md) |
| **Status** | Audit finding — fixed by CoreDAO (refund added). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `_setPricesFromPriceFeeds` reads `updateFee = pyth.getUpdateFee(...)` and requires `msg.value >= updateFee`.
2. It calls `pyth.updatePriceFeeds{value: updateFee}(...)` — only the exact fee is forwarded.
3. Any surplus `msg.value - updateFee` stays on the oracle module; there is no refund path.
4. HARM in the PoC: caller sends 0.02 ETH, fee is 0.01 ETH → 0.01 ETH trapped on `OracleModule`.

---

## The vulnerable code

```solidity
uint updateFee = pyth.getUpdateFee(pythUpdateData);
require(updateFee <= msg.value, "not enough funds to update price feeds");

pyth.updatePriceFeeds{value: updateFee}(pythUpdateData); // @> VULN: excess never refunded
// FIX: refund msg.value - updateFee to msg.sender
```

## Root cause

Fee collection and fee consumption are asymmetric: the module accepts an arbitrary overpay but only spends `updateFee`, with no return of the remainder.

## Preconditions

- Caller can invoke the price-feed update path with native value.
- Caller (or UI/integration) sends more than the exact Pyth fee.

## Attack walkthrough

1. Attacker (or honest user) calls `setPricesFromPriceFeeds{value: 0.02 ether}`.
2. Module forwards 0.01 ETH to Pyth; 0.01 ETH remains on the module.
3. **HARM:** excess is unreimbursed and stuck.

## Diagrams

```mermaid
sequenceDiagram
    participant Caller
    participant Oracle as OracleModule
    participant Pyth as MockPyth

    Caller->>Oracle: setPricesFromPriceFeeds{value: 0.02 ETH}
    Oracle->>Pyth: getUpdateFee()
    Pyth-->>Oracle: 0.01 ETH
    Oracle->>Pyth: updatePriceFeeds{value: 0.01 ETH}
    Note over Oracle: excess 0.01 ETH trapped #59; no refund
```

## Impact

Users/keepers who overpay the Pyth fee permanently lose the surplus. At scale this is continuous value leakage from every overpaying update.

## Sources

- [AuditVault finding #50881](https://github.com/Auditware/AuditVault/blob/main/findings/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.md)
- [Halborn report — CoreDAO NLX](https://www.halborn.com/audits/coredao/nlx)
- Remediation: [NLX-Protocol/nlx-synthetics@c385344](https://github.com/NLX-Protocol/nlx-synthetics/commit/c3853446a41e2e963e087f1c55ac935bfaeaa1a3)

## Fix

**Refund the excess Pyth update fee to the caller.** After `pyth.updatePriceFeeds{value: updateFee}`,
`setPricesFromPriceFeeds` computes `excess = msg.value - updateFee` and, when it is positive,
sends that ETH back to `msg.sender`. Nothing else changes: same storage layout, same function
signature. This is the refund NLX shipped
([a2f22a08](https://github.com/NLX-Protocol/nlx-synthetics/commit/a2f22a08fa824131d9f88fdff1e23684ad84b0db)).

```diff
         pyth.updatePriceFeeds{value: updateFee}(pythUpdateData);
 
+        uint excess = msg.value - updateFee;
+        if (excess > 0) {
+            (bool success, ) = msg.sender.call{value: excess}("");
+            require(success, "Refund failed");
+        }
```

**Why it stops the exploit.** The overpay still reaches the module: 0.02 ETH is sent and 0.01 ETH
is forwarded to Pyth. The new refund then returns the remaining 0.01 ETH to the caller, so the
oracle holds 0. The exploit's own `require(selfBefore - selfAfter == SENT, "caller should lose
full SENT (no refund)")` fails, the run reverts, and the rolled-back state traps nothing.

**Provenance.** Halborn recommended refunding the surplus. NLX added that refund in
`_setPricesFromPriceFeeds` in
[a2f22a08](https://github.com/NLX-Protocol/nlx-synthetics/commit/a2f22a08fa824131d9f88fdff1e23684ad84b0db)
("fix for HAL-01 & HAL-03 vulnerabilities"). The finding's cited hash
[c385344](https://github.com/NLX-Protocol/nlx-synthetics/commit/c3853446a41e2e963e087f1c55ac935bfaeaa1a3)
only moved the same refund to the end of the function, after the price-store loop. This PoC's
reduction has no price-store loop, so the refund sits immediately after `updatePriceFeeds`,
matching a2f22a08. The call uses the protocol's `msg.sender.call` / `require(success, "Refund failed")`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.sol](patch/src/test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.sol);
[test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function_patch.sol](test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` / `test_excessTrapped_standalone` (control, original code) | PASS: caller sends 0.02 ETH, Pyth holds 0.01 ETH, 0.01 ETH trapped on the oracle |
| `test_patched_exploitBlocked` (same overpay, patched code) | PASS: `run()` reverts with `caller should lose full SENT (no refund)`; oracle balance 0, caller still holds 0.02 ETH |
| `test_patched_overpayRefundsExcess` (honest overpay) | PASS: caller pays only 0.01 ETH, excess returned, oracle holds 0, Pyth holds the fee |
| `test_patched_exactFeeStillUpdates` (exact fee) | PASS: 0.01 ETH forwarded to Pyth, no refund due, update count 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same overpay against the fixed module. "Go to the fix" stops on the refund call that returns the
0.01 ETH surplus.
