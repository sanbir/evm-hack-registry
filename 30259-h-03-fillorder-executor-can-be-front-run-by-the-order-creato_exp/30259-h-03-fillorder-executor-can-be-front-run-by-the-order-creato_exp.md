# INIT Capital — fillOrder executor front-run via limitPrice_e36

> **Vulnerability classes:** vuln/logic/order-management · impact/mev/frontrun · impact/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato_exp.sol](test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — order creator can inflate `limitPrice_e36` right before fillOrder so `amtOut` balloons and the executor overpays (theft) |
| **Protocol** | [INIT Capital](https://initcapital.finance) — MarginTradingHook fillOrder |
| **Vulnerable code** | `MarginTradingHook._calculateFillOrderInfo` — amtOut depends on mutable `limitPrice_e36` with no executor-side bound |
| **Bug class** | Slippage protection is one-sided (creator only); updateOrder mutates the price used at fill |
| **Finding** | code4rena — INIT Capital invitational, 2024-01 · #30259 · reporter **said** |
| **Report** | [2024-01-init-capital-invitational](https://code4rena.com/reports/2024-01-init-capital-invitational) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.md) |
| **Status** | Audit finding — INIT confirmed; mitigation is cancel+recreate instead of in-place update. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `fillOrder` computes `amtOut` from `order.limitPrice_e36` (creator's slippage param).
2. On the "long base, coll ≠ tokenOut" branch, `amtOut = ceil(coll * limit / 1e36) - repay`.
3. Creator can `updateOrder` to raise `limitPrice_e36` immediately before fill.
4. **HARM**: executor pays a ballooned `amtOut` of `tokenOut` — pure theft of the delta.

---

## The vulnerable code

```solidity
function _calculateFillOrderInfo(Order memory _order, MarginPos memory _marginPos, address _collToken)
    internal
    returns (uint amtOut, uint repayShares, uint repayAmt)
{
    (repayShares, repayAmt) = _calculateRepaySize(_order, _marginPos);
    uint collTokenAmt = ILendingPool(_marginPos.collPool).toAmtCurrent(_order.collAmt);
    if (_collToken == _order.tokenOut) {
        // ...
    } else {
        if (_marginPos.isLongBaseAsset) {
            // long eth hold usdc
            // @> VULN: amtOut scales with limitPrice_e36
            amtOut = (collTokenAmt * _order.limitPrice_e36).ceilDiv(ONE_E36) - repayAmt;
        } else {
            amtOut = (collTokenAmt * ONE_E36).ceilDiv(_order.limitPrice_e36) - repayAmt;
        }
    }
}
```

**Fix (per finding / INIT):** fillOrder should take min/max limit bounds from the
executor; or `updateOrder` should cancel and create a new order (INIT team's plan).

---

## Root cause

`limitPrice_e36` is treated as immutable intent for the fill math, but
`updateOrder` can rewrite it on a live Active order. The executor has no
on-chain way to pin the price they observed off-chain.

---

## Preconditions

- Active order with creator able to call updateOrder.
- fillOrder pending; executor has approved sufficient tokenOut.
- Position path hits a branch where higher (or lower) limitPrice increases amtOut.

---

## Attack walkthrough

1. Creator opens long-base position; fair `limitPrice_e36 = 1500e36` → fair `amtOut = 1500e18`.
2. Executor prepares to fill at that quote.
3. Creator front-runs: sets `limitPrice_e36 = 15000e36` (10×).
4. fillOrder computes `amtOut = 28500e18` and pulls that from the executor.
5. Creator receives the inflated amount; delta over fair is pure theft.

---

## Diagrams

```mermaid
sequenceDiagram
    participant Creator
    participant Hook as MarginTradingHook
    participant Executor

    Creator->>Hook: createOrder(limit=1500e36)
    Note over Hook: fair amtOut = 1500e18
    Creator->>Hook: updateOrder(limit=15000e36)
    Note over Hook: evil amtOut = 28500e18
    Executor->>Hook: fillOrder
    Hook->>Executor: transferFrom(tokenOut, 28500e18)
    Hook->>Creator: receive inflated amtOut
```

---

## Impact

Direct drain of executor capital proportional to how far limitPrice can be moved.
INIT acknowledged and planned to replace in-place update with cancel+recreate.

---

## Fix

**Cancel the order and create a new one instead of rewriting it in place.** `updateOrder`
no longer overwrites the stored order. It marks the old order Cancelled (status 2) and stores
the new terms under a new order id, which it returns. This is the cancel-and-recreate logic INIT
shipped as `cancelAndCreateNewOrder`. `_calculateFillOrderInfo`, `fillOrder`, the storage layout
and the function's name and parameters are unchanged.

```diff
-    /// @notice updateOrder freely rewrites limitPrice_e36 (the attack vector).
+    /// @notice FIX (INIT's cancelAndCreateNewOrder): an update cancels the order and
+    ///         creates a new one, so the terms behind an order id never change.
     function updateOrder(
         uint256 _posId,
         uint256 _orderId,
         uint256 _triggerPrice_e36,
         address _tokenOut,
         uint256 _limitPrice_e36,
         uint256 _collAmt
-    ) external {
+    ) external returns (uint256 newOrderId) {
         require(_collAmt != 0, "ZERO_VALUE");
         Order storage order = __orders[_orderId];
         require(order.status == 1, "INVALID_INPUT");
         uint256 initPosId = initPosIds[msg.sender][_posId];
         require(initPosId != 0, "POSITION_NOT_FOUND");
-        order.triggerPrice_e36 = _triggerPrice_e36;
-        order.limitPrice_e36 = _limitPrice_e36;
-        order.collAmt = _collAmt;
-        order.tokenOut = _tokenOut;
+        require(order.initPosId == initPosId, "INVALID_INPUT"); // only the order's own position (INIT's cancelOrder)
+        order.status = 2; // FIX: Cancelled - a fillOrder(_orderId) already in flight now reverts
+        newOrderId = ++lastOrderId; // FIX: the new terms get a new order id
+        __orders[newOrderId] = Order({
+            initPosId: initPosId,
+            triggerPrice_e36: _triggerPrice_e36,
+            tokenOut: _tokenOut,
+            limitPrice_e36: _limitPrice_e36,
+            collAmt: _collAmt,
+            status: 1,
+            recipient: msg.sender
+        });
     }
```

**Why it stops the exploit.** The theft needs the creator's front-running `updateOrder` to change
the price of the order the executor is about to fill. With the fix, the 10x price
(`limitPrice_e36 = 15000e36`) goes into a new order 2, and order 1 keeps its fair 1500e36 price
but is Cancelled. The executor's `fillOrder(1)` fails `require(order.status == 1)` with
`INVALID_INPUT` before `amtOut` is computed, so no USDC moves. In the PoC the whole attack is one
`run()` call, which reverts: the creator receives 0 USDC instead of 28,500. Run one call at a time,
the executor keeps all 28,500 USDC. A creator can still re-price, but only through a new order id
that an executor has to choose to fill at the new terms.

**Provenance.** The warden recommended a min/max limit-price bound passed to `fillOrder`. INIT
confirmed the finding and answered that it would make `updateOrder` cancel and create a new order
instead ([code-423n4/2024-01-init-capital-invitational-findings#22](https://github.com/code-423n4/2024-01-init-capital-invitational-findings/issues/22#issuecomment-1929035101)).
INIT's published [MarginTradingHook.sol](https://github.com/init-capital/init-capital-contracts/blob/715c82e053b942b11f84a3c3b29076b2353d7f8b/contracts/hook/MarginTradingHook.sol#L514-L525)
has no `updateOrder`: `cancelAndCreateNewOrder` calls `cancelOrder` and then `_createOrder`. The
patch applies that logic inside the PoC's `updateOrder`, keeping its name and parameters so the
interface and the PoC's `Exploit` stay unchanged. It takes from INIT's `cancelOrder` the check
that the order belongs to the caller's position: without it, any account with a position could
cancel someone else's order. The other checks `_createOrder` runs on the new terms (`tokenOut` is
the base or quote asset, `collAmt` within the position's collateral) belong to sibling findings
and are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.sol](patch/src/test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.sol);
[test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato_patch.sol](test/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_limitPrice_frontrun_stealsFromExecutor` (control, original code) | PASS: creator receives 28,500 USDC (fair fill was 1,500), executor drained to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_INPUT`; creator 0 USDC, executor 0 paid, no order left behind |
| `test_patched_frontRunFillRevertsExecutorKeepsFunds` | PASS: the re-price cancels order 1 (price still 1500e36) and creates order 2 at 15000e36; `fillOrder(1)` reverts; executor keeps 28,500 USDC |
| `test_patched_fillAndRepriceStillWork` | PASS: an untouched order fills for 1,500 USDC; a re-priced order fills under its new id for 2,500 USDC; a stranger cannot cancel another position's order |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the line in `updateOrder` that
cancels order 1 instead of rewriting its price.

---

## Taxonomy

- `severity/high`
- `impact/loss-of-funds/direct-drain`
- `impact/mev/frontrun`
- `genome: spot-price`, `direct-drain`, `frontrun`, `fot-slippage`, `frontrun-exposure`
- `sector/lending`
- `platform/code4rena`

---

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30259-h-03-fillorder-executor-can-be-front-run-by-the-order-creato.md
- Report: https://code4rena.com/reports/2024-01-init-capital-invitational
- Vulnerable source: `code-423n4/2024-01-init-capital-invitational` @ main —
  `contracts/hook/MarginTradingHook.sol#_calculateFillOrderInfo` (L539–L563), `updateOrder`, `fillOrder`
