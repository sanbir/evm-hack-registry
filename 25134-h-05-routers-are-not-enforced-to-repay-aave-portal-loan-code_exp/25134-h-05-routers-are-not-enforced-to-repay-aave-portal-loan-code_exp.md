# [H-05] Connext routers are not enforced to repay the Aave Portal loan

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code.md -->

Real-source PoC. It deploys the **actual audited Connext facets** — `BridgeFacet`,
`RoutersFacet`, `PortalFacet` over the real `LibConnextStorage` `AppStorage`, plus the real
`TokenRegistry` and `ConnextMessage`/`AssetLogic` libraries — and drives the real
`execute → Aave Portal loan → reconcile → withdraw` path. Only the **external Aave pool**
interface (`IAavePool`) is a boundary double; every line of Connext loan/repayment/credit
logic is the unmodified audited source.

- Repo: `github.com/code-423n4/2022-06-connext` @ `4dd6149748b635f95460d4c3924c7e3fb6716967`
- Vulnerable source:
  - `contracts/core/connext/facets/BridgeFacet.sol` — `_reconcile` (router credit, L606-616) and
    `_reconcileProcessPortal` (repay-failure branch returns the full `_amount`, L1016-1022 / L1035-1061)
  - `contracts/core/connext/facets/PortalFacet.sol` — `repayAavePortal` (the out-of-band,
    unenforced repayment)
- AuditVault finding: [#25134](https://github.com/Auditware/AuditVault/blob/main/findings/25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code.md)
  · [Code4rena report](https://code4rena.com/reports/2022-06-connext)

## Root cause

To provide fast liquidity when a router is under-collateralized, `BridgeFacet.execute` draws an
**unbacked Aave Portal loan** on Connext's credit line (`_executePortalTransfer`: `mintUnbacked`
+ `withdraw`), pays the user, and records `portalDebt[transferId]`. Connext — not the router —
is the borrower on Aave's books.

When the slow nomad message later arrives, `_reconcile` calls `_reconcileProcessPortal`, which is
*supposed* to use the bridged funds to repay Aave. But if the swap **or** the
`aavePool.backUnbacked` call fails, the function resets `amountIn = 0` and returns the **entire**
`_amount` (`BridgeFacet.sol#L1022` / `#L1061`). `_reconcile` then credits that full amount to the
router's balance (`s.routerBalances[router][token] += routerAmt`, L611) while `portalDebt` stays
outstanding. Repayment is left to the router calling `PortalFacet.repayAavePortal` **out-of-band**
— which nothing enforces (see Connext's own `FIXME` at `BridgeFacet.sol#L594`). A rogue router
simply `removeRouterLiquidity`-withdraws the credited funds and never repays.

## Exploit walkthrough (numbers)

1. A 1,000,000 DAI transfer routes through the Portal. `_executePortalTransfer` borrows 1,000,000
   DAI from Aave (reserve → 0) and pays the user; `portalDebt = 1,000,000 DAI`.
2. The slow message reconciles. The `backUnbacked` repayment call reverts, so
   `_reconcileProcessPortal` returns the full 1,000,000 DAI and `_reconcile` credits the router's
   balance with 1,000,000 DAI. `portalDebt` remains 1,000,000 DAI.
3. The rogue router calls `removeRouterLiquidityFor` and withdraws the 1,000,000 DAI escrow.
4. **Harm:** the router keeps **1,000,000 DAI**, Aave's reserve is drained by **1,000,000 DAI**
   with no repayment, and Connext is left owing Aave **1,000,000 DAI** it can no longer cover.

Asserted by the test: `router recipient balance == 1,000,000 DAI`,
`getAavePortalDebt(transferId) == 1,000,000 DAI`, Aave reserve `== 0`, diamond escrow `== 0`,
the bridge user still holds their legitimate 1,000,000 DAI.

```mermaid
sequenceDiagram
    participant R as Rogue router
    participant CX as Connext diamond<br/>(Bridge/Routers/Portal facets)
    participant AAVE as Aave Portal
    participant U as Bridge user
    R->>CX: execute() fast transfer (no liquidity)
    CX->>AAVE: mintUnbacked + withdraw 1,000,000 DAI
    AAVE-->>CX: 1,000,000 DAI (unbacked loan)
    CX->>U: pay 1,000,000 DAI<br/>portalDebt = 1,000,000
    Note over CX: slow nomad message arrives
    CX->>AAVE: backUnbacked(1,000,000)  [reverts]
    Note over CX: repay fails -> credit router<br/>portalDebt stays 1,000,000
    R->>CX: removeRouterLiquidity(1,000,000 DAI)
    CX-->>R: 1,000,000 DAI
    Note over R,AAVE: router +1,000,000 DAI, Aave unpaid 1,000,000 DAI
```

## Fix

**Hold bridged funds until the Aave portal loan is repaid.** When `_reconcile` still sees portal debt after `_reconcileProcessPortal`, it no longer adds that amount to `routerBalances`. The tokens stay in the diamond. `settleAavePortal` sends them to Aave. Storage layout and the existing withdrawal interface are unchanged. This is the escrow Code4rena recommended ([issue 143](https://github.com/code-423n4/2022-06-connext-findings/issues/143)); Connext acknowledged it and did not link a fix commit, so the escrow lives in `BridgeFacet` rather than a new contract.

```diff
       toDistribute = _reconcileProcessPortal(amount, token, routers[0], transferId);
+      // Bridged funds stay in this contract while the Aave portal loan is unpaid.
+      if (s.portalDebt[transferId] + s.portalFeeDebt[transferId] != 0) {
+        toDistribute = 0;
+      }
     }

     emit Reconciled(transferId, _origin, routers, token, amount, msg.sender);
   }

+  function settleAavePortal(bytes32 _transferId, address _asset) external {
+    uint256 backing = s.portalDebt[_transferId];
+    uint256 fee = s.portalFeeDebt[_transferId];
+    uint256 total = backing + fee;
+    if (total == 0) revert BridgeFacet__settleAavePortal_repayFailed();
+
+    SafeERC20.safeIncreaseAllowance(IERC20(_asset), s.aavePool, total);
+    (bool success, ) = s.aavePool.call(
+      abi.encodeWithSelector(IAavePool.backUnbacked.selector, _asset, backing, fee)
+    );
+    if (!success) {
+      SafeERC20.safeDecreaseAllowance(IERC20(_asset), s.aavePool, total);
+      revert BridgeFacet__settleAavePortal_repayFailed();
+    }
+
+    s.portalDebt[_transferId] = 0;
+    s.portalFeeDebt[_transferId] = 0;
+  }
```

**Why it stops the exploit.** The slow message still fails `backUnbacked`, and portal debt stays 1,000,000 DAI. The router balance stays 0, so `removeRouterLiquidityFor(1,000,000 DAI)` reverts with `RoutersFacet__removeRouterLiquidity_insufficientFunds`. The diamond still holds the 1,000,000 DAI. The router receives 0.

**Provenance.** Code4rena's mitigation is to escrow the nomad amount when the swap or `backUnbacked` fails, and to settle that escrow instead of crediting the router immediately. Layne Haber agreed an escrow stops the router profiting from a failed reconcile. No fix commit is linked, and the patch does not add a caller denylist. The patched copies retarget relative imports so they compile from `patch/src`; those lines do not change behavior.

**Verified with Foundry.** [patch/src/connext/core/connext/facets/BridgeFacet.sol](patch/src/connext/core/connext/facets/BridgeFacet.sol) and [test/25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code_patch.sol](test/25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_router_takes_aave_portal_loan_and_never_repays` (control, original code) | PASS: router receives 1,000,000 DAI, portal debt stays 1,000,000 DAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: router balance 0, diamond still holds 1,000,000 DAI, debt stays 1,000,000 DAI, withdrawal reverts |
| `test_patched_successfulReconcileRepaysAave` (functionality) | PASS: with repayment enabled, Aave's reserve is restored to 1,000,000 DAI and the router is credited 0 |
| `test_patched_settleRepaysEscrowedPortalDebt` (functionality) | PASS: after a failed reconcile, `settleAavePortal` repays Aave the 1,000,000 DAI escrow and the router balance stays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** highlights the `toDistribute = 0` line in `_reconcile`.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 25134-h-05-routers-are-not-enforced-to-repay-aave-portal-loan-code_exp -vvvvv
```

The registry test deploys the real facets and drives the **full** `execute` (with a real router
ECDSA signature) → `_reconcile` → `removeRouterLiquidityFor`. The browser Playground injects the
combined 36 KB facet runtime at a fixed address (it exceeds the EIP-170 code-size limit) and calls
the audited internal `_executePortalTransfer` directly — the ECDSA/whitelist checks in `execute`
are access control, not the bug; the loan draw, the repay-gap, and the withdrawal all run from the
unmodified audited source.
