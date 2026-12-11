# INIT Capital — Order creator can update tokenOut to arbitrary token

> **Vulnerability classes:** vuln/logic/order-management · impact/mev/frontrun · impact/loss-of-funds/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c_exp.sol](test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — order creator can front-run fillOrder and rewrite `tokenOut` to any high-value token the executor has approved the hook to spend |
| **Protocol** | [INIT Capital](https://initcapital.finance) — MarginTradingHook stop-loss / take-profit orders |
| **Vulnerable code** | `MarginTradingHook.updateOrder` — assigns `order.tokenOut = _tokenOut` with no base/quote validation |
| **Bug class** | Missing invariant re-check on update that exists at create time |
| **Finding** | code4rena — INIT Capital invitational, 2024-01 · #30258 · reporter **said** |
| **Report** | [2024-01-init-capital-invitational](https://code4rena.com/reports/2024-01-init-capital-invitational) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.md) |
| **Status** | Audit finding — confirmed by INIT. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

Sibling finding from the same invitational: #30257 (updateOrder access control), #30259 (limitPrice front-run).

---

## TL;DR

1. `createOrder` enforces `tokenOut ∈ {baseAsset, quoteAsset}`.
2. `updateOrder` rewrites `order.tokenOut` with **no** such check.
3. Executors commonly pre-approve the hook for many tokens to fill diverse orders.
4. **HARM**: creator front-runs fillOrder, sets tokenOut to a high-value approved token,
   fillOrder `transferFrom`s that token from the executor to the creator.

---

## The vulnerable code

```solidity
function updateOrder(
    uint _posId,
    uint _orderId,
    uint _triggerPrice_e36,
    address _tokenOut,
    uint _limitPrice_e36,
    uint _collAmt
) external {
    _require(_collAmt != 0, Errors.ZERO_VALUE);
    Order storage order = __orders[_orderId];
    _require(order.status == OrderStatus.Active, Errors.INVALID_INPUT);
    uint initPosId = initPosIds[msg.sender][_posId];
    _require(initPosId != 0, Errors.POSITION_NOT_FOUND);
    MarginPos memory marginPos = __marginPositions[initPosId];
    uint collAmt = IPosManager(POS_MANAGER).getCollAmt(initPosId, marginPos.collPool);
    _require(_collAmt <= collAmt, Errors.INPUT_TOO_HIGH);
    // @> MISSING: _require(_tokenOut == marginPos.baseAsset || _tokenOut == marginPos.quoteAsset, ...);

    order.triggerPrice_e36 = _triggerPrice_e36;
    order.limitPrice_e36 = _limitPrice_e36;
    order.collAmt = _collAmt;
    order.tokenOut = _tokenOut; // @> VULN
}
```

**Fix:**

```diff
+       _require(_tokenOut == marginPos.baseAsset || _tokenOut == marginPos.quoteAsset, Errors.INVALID_INPUT);
        order.tokenOut = _tokenOut;
```

---

## Root cause

Create-time invariants on order shape are not re-enforced on update. `tokenOut` is
trusted by fillOrder as the asset the executor must pay; mutating it after creation
changes which approved allowance is burned.

---

## Preconditions

- Executor has approved the hook for a high-value token outside the position's pair
  (common for multi-order bots).
- Order is Active and creator can call updateOrder (own position).
- fillOrder is pending in the mempool (or creator can time the rewrite).

---

## Attack walkthrough

1. Creator opens a WETH/USDC position and creates a valid order with `tokenOut = USDC`.
2. Executor holds and approves both USDC and WBTC to the hook.
3. Creator front-runs: `updateOrder(..., tokenOut = WBTC, ...)`.
4. Executor's fillOrder pulls `amtOut` of **WBTC** to the creator.
5. Executor's USDC is untouched; WBTC is stolen.

---

## Diagrams

```mermaid
flowchart LR
    A["createOrder tokenOut=USDC"] --> B["executor approves USDC+WBTC"]
    B --> C["updateOrder tokenOut=WBTC"]
    C --> D["fillOrder transferFrom WBTC"]
    D --> E["creator receives WBTC"]
```

---

## Impact

Direct theft of executor inventory whenever the hook holds multi-token approvals.
Severity raised to High in contest: multi-token executor approvals are common practice.

---

## Taxonomy

- `severity/high`
- `impact/mev/frontrun`
- `genome: wrong-condition`, `frontrun`, `specific-token-type`, `variant`, `frontrun-exposure`
- `sector/lending`
- `platform/code4rena`

---

## Fix

**Require the updated tokenOut to be the position's base or quote asset.** `updateOrder()`
now makes the same check `createOrder()` already makes before it stores the new `_tokenOut`:
it must be `marginPos.baseAsset` or `marginPos.quoteAsset`, otherwise the call reverts with
`INVALID_INPUT`. Nothing else changes: no storage, interface or other function is touched, and
the line count of the file stays the same (the old explanatory comment is replaced).

```diff
         require(_collAmt <= collAmt, "INPUT_TOO_HIGH");
-        // @> VULN: order.tokenOut is assigned from the caller-supplied
-        // `_tokenOut` with NO check that it is still baseAsset or quoteAsset.
-        // createOrder enforces that invariant; updateOrder does not. A
-        // malicious creator can front-run fillOrder and rewrite tokenOut to
-        // any high-value token the executor has pre-approved the hook to
-        // spend — fillOrder then transferFrom's that token from the executor.
-        // FIX (per finding):
-        //   require(_tokenOut == marginPos.baseAsset || _tokenOut == marginPos.quoteAsset, "INVALID_INPUT");
+        // FIX: the new `_tokenOut` must still be the position's baseAsset or
+        // quoteAsset — the same invariant createOrder enforces. Without this
+        // check a malicious creator could front-run fillOrder and rewrite
+        // tokenOut to any high-value token the executor has pre-approved the
+        // hook to spend, and fillOrder would transferFrom that token from the
+        // executor. INIT's shipped hook re-runs this check on every new
+        // tokenOut (cancelAndCreateNewOrder -> _createOrder).
+        require(_tokenOut == marginPos.baseAsset || _tokenOut == marginPos.quoteAsset, "INVALID_INPUT");
         order.triggerPrice_e36 = _triggerPrice_e36;
         order.limitPrice_e36 = _limitPrice_e36;
         order.collAmt = _collAmt;
```

**Why it stops the exploit.** The theft needs the front-running `updateOrder(..., tokenOut = WBTC, ...)`
to stick, so that `fillOrder` pulls WBTC from the executor. WBTC is not in the position's
{WETH, USDC} pair, so the patched `updateOrder` reverts with `INVALID_INPUT` and the order keeps
`tokenOut = USDC`. In the PoC the whole attack is one `run()` call, which reverts: the creator gets
0 WBTC instead of 10. With the steps run one by one, the rejected rewrite leaves the order intact
and the executor's fill pays the 10 USDC the order asked for, while its 10 pre-approved WBTC stay put.

**Provenance.** INIT confirmed the finding
([code-423n4/2024-01-init-capital-invitational-findings#23](https://github.com/code-423n4/2024-01-init-capital-invitational-findings/issues/23)).
In INIT's published [MarginTradingHook.sol](https://github.com/init-capital/init-capital-contracts/blob/main/contracts/hook/MarginTradingHook.sol)
`updateOrder` no longer exists: `cancelAndCreateNewOrder` cancels the order and re-creates it
through `_createOrder`, which requires `_tokenOut == marginPos.baseAsset || _tokenOut == marginPos.quoteAsset`
for every new `tokenOut`. The patch adopts only that check, placed in `updateOrder` as the warden
recommended. The cancel-and-recreate restructuring (a fresh order id, an ownership check in
`cancelOrder`) belongs to the sibling findings H-01 and H-03 and is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.sol](patch/src/test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.sol);
[test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c_patch.sol](test/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_updateOrder_tokenOut_stealsFromExecutor` (control, original code) | PASS: creator holds 10 WBTC taken from the executor, executor's 10 USDC untouched |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_INPUT`; creator 0 WBTC, no order left behind |
| `test_patched_frontRunRejected_executorKeepsWbtc` (attack steps one by one) | PASS: rewrite to WBTC reverts, order still USDC; the fill pays 10 USDC, executor keeps its 10 WBTC |
| `test_patched_updateOrderWithinPairStillWorks` (functionality) | PASS: price, size and tokenOut (USDC ↔ WETH) update; the fill pays 10 WETH to the creator |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the new check in `updateOrder`,
where the rewrite to WBTC reverts.

---

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30258-h-02-orders-creator-can-update-tokenout-to-arbitrary-token-c.md
- Report: https://code4rena.com/reports/2024-01-init-capital-invitational
- Vulnerable source: `code-423n4/2024-01-init-capital-invitational` @ main —
  `contracts/hook/MarginTradingHook.sol#updateOrder` (L504–L526)
