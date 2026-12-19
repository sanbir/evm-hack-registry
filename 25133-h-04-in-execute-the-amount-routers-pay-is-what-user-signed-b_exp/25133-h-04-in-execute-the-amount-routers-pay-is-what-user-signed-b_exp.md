# Connext — routers pay signed amount on `execute`, credited only `bridgedAmt` on reconcile

> **Vulnerability classes:** vuln/bridge/amount-mismatch · vuln/logic/wrong-condition · genome: wrong-condition · fot-slippage · direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_exp.sol](test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.md -->
<!-- date: 2022-06 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/bridge` · genome: `wrong-condition` · `specific-token-type` · `fot-slippage` · `direct-drain`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — fast-path routers systematically lose the origin-swap slippage gap |
| **Protocol** | [Connext](https://code4rena.com/reports/2022-06-connext) |
| **Vulnerable code** | `BridgeFacet._handleExecuteLiquidity` debits routers from `_args.amount` |
| **Bug class** | Signed vs bridged amount mismatch across execute / reconcile |
| **Finding** | Code4rena 2022-06-connext · H-04 · #25133 |
| **Report** | [code4rena.com/reports/2022-06-connext](https://code4rena.com/reports/2022-06-connext) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.md) |
| **Status** | Resolved (sponsor). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Origin `xcall` swaps adopted → local; only `bridgedAmt` is messaged.
2. Destination `execute` (fast path) debits routers from the **user-signed** `_args.amount`.
3. `_reconcile` credits routers only `action.amnt()` (= bridgedAmt).
4. HARM: signed 100, bridged 90 → router net loss ≈ 9.95 after liq fee (debit 99.95, credit 90).

---

## The vulnerable code

```solidity
// _handleExecuteLiquidity (fast path)
toSwap = _getFastTransferAmount(_args.amount, feeNum, feeDen);
uint256 routerAmount = toSwap / pathLen;
for (...) {
    routerBalances[_args.routers[i]][_args.local] -= routerAmount; // @> VULN: uses signed amount
}
// reconcile later: credit bridgedAmt only
```

**Fix:** debit (and identify) transfers using the bridged/message amount, not the pre-slippage signed amount.

---

## Root cause

ExecuteArgs carries the amount the user signed on origin. After `swapToLocalAssetIfNeeded`, the nomad message amount can be smaller (swap slippage / deflationary transfer). Fast liquidity uses the larger figure; reconciliation uses the smaller one — routers fund the difference.

---

## Preconditions

- Origin path incurs slippage (or fee-on-transfer) so `bridgedAmt < signed amount`.
- Destination uses fast-path routers (not pure slow reconcile-first).

---

## Attack walkthrough

1. `xcall` with signed 100; swap yields bridged 90.
2. Fast `execute` debits router ≈ 99.95 local.
3. `reconcile` credits 90.
4. **HARM:** router inventory down by ≈ 9.95.

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Origin as Origin xcall
    participant Router
    participant Dest as Destination BridgeFacet

    User->>Origin: xcall signed=100
    Origin->>Origin: swap to local bridgedAmt=90
    Origin-->>Dest: message amount=90
    Dest->>Router: execute debit from signed 100
    Note over Router: balance -= ~99.95
    Dest->>Router: reconcile credit 90
    Note over Router: net loss ~9.95
```

---

## Impact

Routers providing fast liquidity on low-liquidity / high-slippage assets lose inventory equal to the origin slippage gap. Can be abused to drain router balances on thin markets.

---

## Fix

**Debit fast-path routers the bridged amount, not the signed amount.** `_handleExecuteLiquidity` takes the liquidity fee on `bridgedAmount[_transferId]`, the amount the message carries and `reconcile` credits. `ExecuteArgs.amount` is no longer an input to that debit. The storage layout and the external interface are unchanged.

This is the rule Connext shipped ([commit f41a156](https://github.com/connext/nxtp/commit/f41a156b55a01837c8f57a77e52781f74406e1cd)): after the origin swap, the transfer id is hashed from `bridgedAmt`, so the amount routers supply is the bridged amount. This model does not check a transfer id, so the debit reads the stored bridged amount directly.

```diff
     ) private returns (uint256, address) {
-        uint256 toSwap = _args.amount;
+        uint256 toSwap = bridgedAmount[_transferId];

         if (_isFast) {
             uint256 pathLen = _args.routers.length;

-            // Calculate amount that routers will provide with the fast-liquidity fee deducted.
-            toSwap = _getFastTransferAmount(_args.amount, LIQ_FEE_NUM, LIQ_FEE_DEN);
+            // Liquidity fee on the bridged message amount, not the user-signed amount.
+            toSwap = _getFastTransferAmount(bridgedAmount[_transferId], LIQ_FEE_NUM, LIQ_FEE_DEN);

             // Save the addresses of all routers providing liquidity for this transfer.
             routedTransfers[_transferId] = _args.routers;

             {
                 // for each router, assert they are approved, and deduct liquidity
                 uint256 routerAmount = toSwap / pathLen;
                 for (uint256 i; i < pathLen; ) {
-                    // decrement routers liquidity — FIX: debit using bridgedAmt (message amount), not signed amount
-                    routerBalances[_args.routers[i]][_args.local] -= routerAmount; // @> VULN: debit uses _args.amount (signed), not bridgedAmt
+                    // decrement routers liquidity by the fee-adjusted bridged amount
+                    routerBalances[_args.routers[i]][_args.local] -= routerAmount;
```

**Why it stops the exploit.** `run()` signs 100 and bridges 90. The patched debit is `90 * 9995 / 10000` = 89.955 LOCAL. The run requires that debit to be 99.95 (the fee on the signed 100) and reverts with `debited signed-based amount`. The revert rolls the call back: the router still holds its 200 LOCAL seed, and `reconcile` does not run. When `execute` and `reconcile` are allowed to finish, the router is debited 89.955 and credited 90, so the balance is 200.045 LOCAL (the 0.045 fee). A second transfer with signed = bridged = 50 debits 49.975 and credits 50; after both, the balance is 200.07 LOCAL.

**Provenance.** [Connext commit f41a156](https://github.com/connext/nxtp/commit/f41a156b55a01837c8f57a77e52781f74406e1cd), linked from the sponsor's resolution on [Code4rena issue 222](https://github.com/code-423n4/2022-06-connext-findings/issues/222). The warden's mitigation was to update the spending amount for swap slippage and deflationary tokens. The sponsor first said routers already earn a consistent return on the bridged amount, then agreed a transfer id built from the signed amount makes routers front too much, and shipped the commit. The patch follows that rule. It does not hash a new transfer id, because this reduction lets the caller pick the id and already stores the message amount in `bridgedAmount`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.sol](patch/src/test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.sol);
[test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_patch.sol](test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: debit 99.95, credit 90, router balance 190.05 LOCAL (loss 9.95) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `debited signed-based amount`; router seed stays 200 LOCAL |
| `test_patched_fastPathPaysBridgedAmount` (functionality) | PASS: slippage cycle ends at 200.045 LOCAL (fee 0.045 on 90); the following flat 50 transfer leaves 200.07 LOCAL |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed facet. "Go to the fix" stops on the fee calculation that now uses `bridgedAmount`.

## How to reproduce

```bash
cd evm-hack-registry/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_exp
forge test -vvv
```

---

## Sources

- [AuditVault finding #25133](https://github.com/Auditware/AuditVault/blob/main/findings/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.md)
- [Code4rena report 2022-06-connext](https://code4rena.com/reports/2022-06-connext)
- Reduced from [code-423n4/2022-06-connext@b4532655](https://github.com/code-423n4/2022-06-connext/blob/b4532655071566b33c41eac46e75be29b4a381ed/contracts/contracts/core/connext/facets/BridgeFacet.sol) `xcall` / `_handleExecuteLiquidity` / `_reconcile`
