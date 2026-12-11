# INIT Capital — MoneyMarketHook#_handleRepay can leave user tokens stuck

> **Vulnerability classes:** vuln/logic/accounting · impact/loss-of-funds/locked-funds · impact/mev/frontrun

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a_exp.sol](test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.md -->
<!-- date: 2023-12 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — user tokens transferred into MoneyMarketHook for a repay can be permanently stranded when actual position debt is less than the user-supplied share amount (e.g. after a front-running liquidation) |
| **Protocol** | [INIT Capital](https://initcapital.finance) — MoneyMarketHook repay path |
| **Vulnerable code** | `MoneyMarketHook._handleRepay` — computes `repayAmt` from caller-supplied shares only |
| **Bug class** | Missing min(shares, positionDebtShares) before transferFrom into the hook |
| **Finding** | code4rena — INIT Capital, 2023-12 · #29591 · reporter **said** |
| **Report** | [2023-12-initcapital](https://code4rena.com/reports/2023-12-initcapital) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.md) |
| **Status** | Audit finding — caught in contest (not exploited on-chain). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC); real code targets `^0.8.19` |

This is an **audit finding**, not a historical on-chain incident. Sibling INIT Capital
findings from the same contest: #29589, #29590.

---

## TL;DR

1. `MoneyMarketHook._handleRepay` converts the **caller-supplied** `_params[i].shares`
   into `repayAmt` via `debtShareToAmtCurrent` and `transferFrom`s that full amount
   from the user **into the hook**.
2. It never reads the position's **actual** remaining debt shares from PosManager.
3. `InitCore._repay` later silently does `sharesToRepay = min(shares, positionDebtShares)`
   and only pulls that smaller amount out of the hook into the pool.
4. **HARM**: if a liquidator front-runs and zeros the debt, the user's full repay amount
   is pulled into the hook and **none** of it is consumed — tokens stuck with no user
   withdraw path (requires hook upgrade to recover).

---

## The vulnerable code

`MoneyMarketHook.sol#_handleRepay` (verbatim spirit):

```solidity
function _handleRepay(uint _offset, bytes[] memory _data, uint _initPosId, RepayParams[] memory _params)
    internal
    returns (uint, bytes[] memory)
{
    for (uint i; i < _params.length; i = i.uinc()) {
        address uToken = ILendingPool(_params[i].pool).underlyingToken();
        // @> VULN: no min against actual position debt shares
        uint repayAmt = ILendingPool(_params[i].pool).debtShareToAmtCurrent(_params[i].shares);
        _ensureApprove(uToken, repayAmt);
        IERC20(uToken).safeTransferFrom(msg.sender, address(this), repayAmt);
        _data[_offset] =
            abi.encodeWithSelector(IInitCore.repay.selector, _params[i].pool, _params[i].shares, _initPosId);
        _offset = _offset.uinc();
    }
    return (_offset, _data);
}
```

InitCore silently caps:

```solidity
uint positionDebtShares = IPosManager(POS_MANAGER).getPosDebtShares(_posId, _pool);
uint sharesToRepay = _shares < positionDebtShares ? _shares : positionDebtShares;
uint amtToRepay = ILendingPool(_pool).debtShareToAmtCurrent(sharesToRepay);
IERC20(tokenToRepay).safeTransferFrom(msg.sender, _pool, amtToRepay); // msg.sender = hook
```

**Fix:** check provided shares against actual debt shares before the transferFrom
(e.g. `shares = min(params.shares, getPosDebtShares(...))`).

---

## Root cause

The hook is a temporary escrow for the multicall repay path, but it sizes the escrow
from **user intent** rather than **on-chain residual debt**. Any reduction of debt
between the user's intent and InitCore's execution (liquidation, partial repay race)
leaves a non-zero residual balance inside a contract with no public withdraw.

---

## Preconditions

- User constructs a MoneyMarketHook repay for shares ≥ current position debt
  (typically a "repay all" path).
- Position debt can decrease before the hook's multicall executes (liquidator
  front-run is the canonical case).
- Hook has no recovery path for over-pulled underlying without an upgrade.

---

## Attack walkthrough

1. User has position with `DEBT_SHARES` outstanding; prepares to repay all via hook.
2. Liquidator front-runs and liquidates the full debt → `positionDebtShares = 0`.
3. User's hook repay runs: pulls `debtShareToAmtCurrent(DEBT_SHARES)` into the hook.
4. InitCore.repay caps at 0 shares → transfers 0 out of the hook.
5. Full amount remains stuck in the hook; user balance is reduced.

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Hook as MoneyMarketHook
    participant Liq as Liquidator
    participant Core as InitCore
    participant Pool as LendingPool

    User->>Hook: handleRepay(shares=DEBT)
    Note over Liq,Pool: front-run: liquidate position debt to 0
    Liq->>Pool: liquidate(posId)
    Hook->>User: transferFrom(full repayAmt)
    Hook->>Core: repay(shares=DEBT)
    Core->>Core: sharesToRepay = min(DEBT, 0) = 0
    Core->>Pool: transferFrom(hook, 0)
    Note over Hook: full repayAmt stuck forever
```

---

## Impact

Concrete fund lock: the user's full intended repay amount is permanently stranded
in MoneyMarketHook. INIT team noted the hook is upgradeable so funds are
recoverable by admin upgrade, but users face a temporary lock and every incident
requires an upgrade — judge kept High given likelihood under liquidation races.

---

## Fix

**Cap the hook's repay pull at the position's actual debt shares.** `handleRepay` now reads the
position's remaining debt shares and pulls `debtShareToAmtCurrent(min(requested, actual))`
instead of converting the caller-supplied shares. The call to `InitCore.repay` is unchanged (it
still gets the caller's shares and applies its own cap); storage layout and the external
interface are unchanged. This is the change INIT Capital shipped: its deployed, verified
[MoneyMarketHook on Mantle](https://mantlescan.xyz/address/0x06cab8cbd9bb02db40eba963a8c38d4c5924da84#code)
computes `repayShares` the same way in `_handleRepay`.

```diff
     function handleRepay(uint256 _initPosId, RepayParams memory _params) external {
         address uToken = MockLendingPool(_params.pool).underlyingToken();
-        // @> VULN: repayAmt is derived solely from the CALLER-SUPPLIED shares —
-        // never min()'d against PosManager.getPosDebtShares(_initPosId, pool).
-        // The full amount is pulled into THIS hook. InitCore.repay later silently
-        // caps at the (possibly much smaller) actual position debt and only
-        // transfers THAT smaller amount out of the hook into the pool — any
-        // surplus is permanently stuck (no withdraw path on the hook).
-        // FIX (per finding): also check provided shares against actual debt
-        // shares inside InitCore/PosManager before transferFrom, e.g.
-        //   uint actual = IPosManager(POS_MANAGER).getPosDebtShares(_initPosId, _params.pool);
-        //   uint shares = _params.shares < actual ? _params.shares : actual;
-        //   uint repayAmt = ILendingPool(_params.pool).debtShareToAmtCurrent(shares);
-        uint256 repayAmt = MockLendingPool(_params.pool).debtShareToAmtCurrent(_params.shares);
+        // FIX (as in INIT's deployed MoneyMarketHook): size the pull from the
+        // position's ACTUAL remaining debt, not from the caller-supplied shares.
+        // Read the position's debt shares (MockLendingPool stands in for
+        // PosManager.getPosDebtShares) and convert min(requested, actual) — the
+        // same cap InitCore.repay applies — so the hook never pulls more than
+        // InitCore moves on to the pool and nothing is left behind in the hook.
+        // After a front-running liquidation zeros the debt, repayAmt is 0.
+        // InitCore.repay still receives the caller's shares and applies its own
+        // cap, exactly as in the shipped code.
+        uint256 posDebtShares = MockLendingPool(_params.pool).getPosDebtShares(_initPosId);
+        uint256 repayShares = _params.shares <= posDebtShares ? _params.shares : posDebtShares;
+        uint256 repayAmt = MockLendingPool(_params.pool).debtShareToAmtCurrent(repayShares);
         MockToken(uToken).transferFrom(msg.sender, address(this), repayAmt);
         // hook must approve core (stand-in for _ensureApprove)
         MockToken(uToken).approve(address(core), repayAmt);
```

**Why it stops the exploit.** The harm needs the hook to pull an amount sized from the
caller's 1000e18 shares after the liquidation has already zeroed the position's debt. With the
fix the hook reads the position's debt (0), so `repayShares` and `repayAmt` are 0 and
`transferFrom` takes nothing from the user. `InitCore.repay` caps at the same 0 debt and moves
nothing, so the hook's balance stays 0. The Exploit's own check `require(stuck == DEBT_SHARES)`
then reverts with `harm not demonstrated: tokens not stuck in hook`. Replaying the same steps
without that check, the user keeps all 1,000 USDC and the hook holds 0.

**Provenance.** The Code4rena report recommends checking the provided shares against the actual
debt shares in `InitCore`/`PosManager`; the sponsor confirmed the issue
([issue #28](https://github.com/code-423n4/2023-12-initcapital-findings/issues/28)) without
linking a fix PR. INIT Capital's deployed
`MoneyMarketHook._handleRepay` reads `IPosManager(POS_MANAGER).getPosDebtShares(_initPosId, pool)`,
takes `min(_params[i].shares, posDebtShares)` and converts that; the patch ports those three
lines into the PoC's reduced hook, with `MockLendingPool` standing in for `PosManager`. The
deployed code also has a WNATIVE/`msg.value` branch and skips a zero `transferFrom`; both are
unrelated to this bug and are not ported. The patch rewrites the vulnerable comment block in
place so the line numbers stay the same.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.sol](patch/src/test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.sol);
[test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a_patch.sol](test/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_handleRepay_tokensStuckAfterLiquidation` (control, original code) | PASS: 1000e18 USDC stuck in the hook, debt 0, user balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm not demonstrated: tokens not stuck in hook`; hook and pool hold 0 |
| `test_patched_liquidatedRepayPullsNothing` (same steps, no require) | PASS: user keeps 1000e18, hook holds 0, debt stays 0 |
| `test_patched_fullRepayConsumesAll` (functionality) | PASS: full 1000e18 repay reaches the pool, debt 0, hook empty |
| `test_patched_partialAndOverRequestedRepay` (functionality) | PASS: 400e18 partial repay leaves 600e18 debt; a 1000e18 request then pulls only 600e18, user keeps the other 1000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the `min()` that caps the repay
shares at the position's 0 remaining debt.

---

## Taxonomy

- `severity/high`
- `impact/mev/frontrun`
- `genome: frozen-funds`, `frontrun`, `frontrun-exposure`, `liquidation-underwater`
- `sector/lending`
- `platform/code4rena`

---

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/29591-h-03-handlerepay-of-moneymarkethook-does-not-consider-the-a.md
- Report: https://code4rena.com/reports/2023-12-initcapital
- Vulnerable source (audited contest repo): `code-423n4/2023-12-initcapital` @ main —
  `contracts/hook/MoneyMarketHook.sol` (`_handleRepay`), `contracts/core/InitCore.sol` (`_repay`)
