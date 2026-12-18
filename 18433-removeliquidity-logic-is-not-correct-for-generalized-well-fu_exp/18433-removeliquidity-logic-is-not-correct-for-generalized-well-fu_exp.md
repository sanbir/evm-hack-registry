# Beanstalk Wells — `removeLiquidity` is wrong for generalized (non-linear) Well functions

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/math/invariant-violation · impact/loss-of-funds/lp-value-transfer

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp.sol](test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.md -->
<!-- date: 2023-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `removeLiquidity` withdraws a fixed proportional share of reserves; for a non-linear Well function this breaks the Well invariant so one LP extracts value from another (direct LP loss of funds) |
| **Protocol** | [Beanstalk Wells / Basin](https://github.com/BeanstalkFarms/Basin) — generalized constant-function AMM |
| **Vulnerable code** | `Well.removeLiquidity` — `tokenAmountsOut[i] = lpAmountIn * reserves[i] / lpTokenSupply` (does not invert the Well function) |
| **Bug class** | Wrong condition / linearity assumption / invariant violation |
| **Finding** | Cyfrin — Beanstalk Wells, 2023-06 · #18433 · reporter **Hans** |
| **Report** | [2023-06-16-Beanstalk wells.md](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2023-06-16-Beanstalk%20wells.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.md) |
| **Status** | Audit finding — caught in review. Beanstalk added `IWellFunction.calcLPTokenUnderlying` so the Well function decides removeLiquidity outputs. |
| **Compiler** | `^0.8.17` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The
`Well.addLiquidity` / `removeLiquidity` bodies are copied **verbatim** from
BeanstalkFarms/Wells commit `e5441fc`; the `QuadraticWell` Well function is copied
**verbatim** from the finding's PoC (a Numoen-style quadratic curve).

---

## TL;DR

1. `addLiquidity` mints LP using the Well function (`calcLpTokenSupply`), so the
   invariant holds on the way in.
2. `removeLiquidity` does **not** invert the Well function — it pays out a flat
   proportional share: `lpAmountIn * reserves[i] / lpTokenSupply`.
3. Proportional withdrawal is value-preserving only if the Well function is
   linear. On the quadratic Well it is not: the withdrawer is over- or under-paid,
   the invariant breaks, and value moves between LPs.
4. Honest LP deposits **[1, 1]**, recovers only **[0.75, 0.5]**. The first
   withdrawer deposits **[2, 1]**, recovers **[2.25, 1.5]** — pocketing exactly the
   honest LP's **[0.25, 0.5]**.

---

## The vulnerable code

`Well.removeLiquidity` (verbatim, `src/Well.sol` L453):

```solidity
_burn(msg.sender, lpAmountIn);
for (uint i; i < _tokens.length; ++i) {
    tokenAmountsOut[i] = (lpAmountIn * reserves[i]) / lpTokenSupply; // @> flat proportional split
    ...
    _tokens[i].safeTransfer(recipient, tokenAmountsOut[i]);
    reserves[i] = reserves[i] - tokenAmountsOut[i];
}
```

Contrast `addLiquidity`, which *does* use the Well function (verbatim, `src/Well.sol` L416):

```solidity
lpAmountOut = _calcLpTokenSupply(wellFunction(), reserves) - totalSupply();
```

The finding's `QuadraticWell` (verbatim): `s = b_0 - (PRICE_BOUND - b_1/2)² / PRECISION`.

---

## Root cause

`removeLiquidity` hard-codes the constant-product intuition that "burning fraction
`f` of LP returns fraction `f` of every reserve". That inverse is only correct for
a linear/constant-product curve. Because `addLiquidity` mints via the Well function
but `removeLiquidity` ignores it, the two operations are inconsistent for any
non-linear Well function — the exact "generalized Well function" case the protocol
advertises support for. The mismatch breaks `totalSupply == calcLpTokenSupply(reserves)`
and lets whoever withdraws in the wrong direction extract value from the other LPs.

## Preconditions

- A Well deployed with a non-linear Well function (the protocol explicitly intends
  to support these; the finding uses Numoen's quadratic curve) — permissionless.
- Two or more LPs with liquidity in the Well (ordinary usage; no privileged role).

## Attack walkthrough

From [output.txt](output.txt):

1. Honest LP adds **[1, 1]** → receives `0.75e18` LP; reserves `(1, 1)`.
2. First LP adds **[2, 1]** → reserves `(3, 2)`, total LP `3e18`; it holds `2.25e18` LP.
3. First LP removes all `2.25e18` LP. Proportional payout = `[2.25, 1.5]`, so
   reserves fall to `(0.75, 0.5)`, supply to `0.75e18`.
4. Honest LP removes its `0.75e18` LP. Proportional payout = `[0.75, 0.5]`.
5. **HARM:** the honest LP deposited `[1, 1]` and recovered `[0.75, 0.5]` — a loss
   of `0.25` token0 + `0.5` token1. The first withdrawer deposited `[2, 1]` and
   recovered `[2.25, 1.5]` — a gain of exactly `[0.25, 0.5]`. Value was transferred
   between LPs by the buggy proportional math.

## Diagrams

```mermaid
flowchart TD
    A[Honest LP adds 1,1 -> 0.75e18 LP, invariant holds] --> B[First LP adds 2,1 -> reserves 3,2 supply 3e18]
    B --> C[First LP removes 2.25e18 LP]
    C --> D[proportional payout 2.25, 1.5 -- ignores Well function]
    D --> E[reserves left 0.75, 0.5 for 0.75e18 LP -- invariant broken]
    E --> F[Honest LP removes 0.75e18 LP -> only 0.75, 0.5 back]
    F --> G[Honest LP lost 0.25 token0 + 0.5 token1 -> first withdrawer gained it]
```

```mermaid
sequenceDiagram
    participant H as Honest LP
    participant W as Well (quadratic function)
    participant A as First LP (beneficiary)
    H->>W: addLiquidity [1,1] (mint via Well function -> 0.75e18 LP)
    A->>W: addLiquidity [2,1] (reserves 3,2 supply 3e18 -> 2.25e18 LP)
    A->>W: removeLiquidity 2.25e18 (proportional -> [2.25, 1.5])
    Note over W: proportional split ignores the Well function -> invariant broken
    H->>W: removeLiquidity 0.75e18 (proportional -> only [0.75, 0.5])
    Note over H,A: honest LP -0.25/-0.5 #59; first LP +0.25/+0.5
```

## Remediation

Compute `removeLiquidity` outputs via the Well function instead of a fixed
proportional split. Beanstalk added `IWellFunction.calcLPTokenUnderlying`, which
returns the reserve amounts underlying a given LP quantity, so the Well function
itself decides how much to return and can preserve its own invariant
([commit 5271e9a](https://github.com/BeanstalkFarms/Basin/pull/57/commits/5271e9a454d1dd04848c3a7ce85f7d735a5858a0)).

## Fix

**Let the Well function decide what removeLiquidity pays out.** `removeLiquidity` no longer
computes `lpAmountIn * reserves[i] / lpTokenSupply` itself: it calls the new
`IWellFunction.calcLPTokenUnderlying` through an internal `_calcLPTokenUnderlying` helper. This is
the fix Beanstalk shipped ([Basin commit 5271e9a](https://github.com/BeanstalkFarms/Basin/pull/57/commits/5271e9a454d1dd04848c3a7ce85f7d735a5858a0)).
The finding's `QuadraticWell` must now implement that function, so it gets one. No storage
variable and no other function changes.

```diff
     function calcLpTokenSupply(uint[] memory reserves, bytes calldata data)
         external
         view
         returns (uint lpTokenSupply);
+    function calcLPTokenUnderlying(uint lpTokenAmount, uint[] memory reserves, uint lpTokenSupply, bytes calldata data)
+        external
+        view
+        returns (uint[] memory underlyingAmounts); // FIX: the Well function decides what an LP token redeems for
 }
```

```diff
+    /// @dev FIX: s is linear in b_0 (ds/db_0 = 1) and quadratic in b_1, so the only payout that keeps
+    ///      the invariant AND pays every LP token the same (no gain from exiting first) is l of token 0
+    ///      for l LP, b_1 unchanged. (For constant product the same rule gives the proportional split.)
+    function calcLPTokenUnderlying(uint lpTokenAmount, uint[] memory reserves, uint, bytes calldata)
+        external
+        pure
+        override
+        returns (uint[] memory underlyingAmounts)
+    {
+        underlyingAmounts = new uint[](reserves.length);
+        underlyingAmounts[0] = lpTokenAmount;
+    }
```

```diff
+    function _calcLPTokenUnderlying(
+        Call memory _wellFunction,
+        uint lpTokenAmount,
+        uint[] memory reserves,
+        uint lpTokenSupply
+    ) internal view returns (uint[] memory tokenAmounts) {
+        tokenAmounts = IWellFunction(_wellFunction.target).calcLPTokenUnderlying(lpTokenAmount, reserves, lpTokenSupply, _wellFunction.data);
+    }
 ...
         tokenAmountsOut = new uint[](_tokens.length);
         _burn(msg.sender, lpAmountIn);
+        tokenAmountsOut = _calcLPTokenUnderlying(wellFunction(), lpAmountIn, reserves, lpTokenSupply); // FIX
         for (uint i; i < _tokens.length; ++i) {
-            tokenAmountsOut[i] = (lpAmountIn * reserves[i]) / lpTokenSupply; // @> VULN: fixed proportional split assumes a LINEAR Well function; wrong for non-linear curves -> LP value mis-distributed
             if (tokenAmountsOut[i] < minTokenAmountsOut[i]) revert SlippageOut(tokenAmountsOut[i], minTokenAmountsOut[i]);
```

**Why it stops the exploit.** The attack needs the proportional split: the first LP burns 2.25e18
of 3e18 LP and takes [2.25, 1.5], which leaves reserves (0.75, 0.5) that, by the Well function, back
only 0.1875e18 LP while 0.75e18 is still outstanding. With the fix the quadratic Well function pays
[2.25, 0]: 1 token0 per LP token, token1 reserve unchanged. The remaining reserves (0.75, 2) back
exactly the honest LP's 0.75e18 LP, so the invariant holds, and the honest LP is paid 0.75 token0
whether it exits first or last. The first withdrawer gains nothing by going first; it ends with no
token1 instead of +0.5. The PoC's own harm check (`victimOut1 == 0.5e18`) then fails, so `run()`
reverts with `victim token1 out unexpected` and every transfer is rolled back.

On this curve token1 has zero marginal value once `b1` reaches `2 * PRICE_BOUND`, which the first
LP's [2, 1] deposit causes. That is why neither LP gets token1 back in the patched run: the token1
left in the Well (2e18 at zero supply) is worth nothing by the Well function. This is a property of
the finding's toy curve, not of the fix, and it hits both LPs the same.

**Provenance.** `removeLiquidity`, the `_calcLPTokenUnderlying` helper and the interface function
follow Basin commit 5271e9a (Cyfrin recommended the same idea under the name
`calcWithdrawFromLp`). That commit only shipped proportional implementations
(`ProportionalLPToken` for the constant-product functions), so the finding's `QuadraticWell` had no
`calcLPTokenUnderlying`; the one here is ours. It is derived from the curve
`s = b0 - (PRICE_BOUND - b1/2)^2 / PRECISION`: because `s` is linear in `b0` and quadratic in `b1`,
paying `l` token0 for `l` LP is the only payout that keeps the invariant and pays every LP token the
same. Applied to constant product, the same rule gives the proportional split, which is why the
original code was correct there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.sol](patch/src/test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.sol);
[test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_patch.sol](test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_patch.sol)
runs the same `Exploit` against it and replays its four steps in both exit orders.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_proportionalRemove_onQuadraticWell_transfersValueBetweenLPs` (control, original code) | PASS: honest LP recovers [0.75, 0.5] of its [1, 1]; first LP nets +0.5 token1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim token1 out unexpected`; honest LP keeps [1, 1], attacker keeps [2, 1] |
| `test_patched_firstWithdrawerGainsNothing` (same steps, both exit orders) | PASS: invariant 0 after every exit; honest LP gets 0.75 token0 either way, first LP 2.25 token0, no token1 gain |
| `test_patched_addRemoveKeepsInvariant` (Well still works) | PASS: add, partial remove, add, full remove; invariant 0 throughout; slippage check still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Well. "Go to the fix" stops on the `removeLiquidity` line that now
asks the Well function for the payout.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: PASS — honest LP deposits [1,1] but recovers [0.75, 0.5]; the first
# withdrawer deposits [2,1] and recovers [2.25, 1.5], pocketing the honest LP's
# [0.25, 0.5].
```

PoC source: [test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp.sol](test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp.sol)
— verbatim `Well.addLiquidity`/`removeLiquidity` and the finding's verbatim
`QuadraticWell`.

> Note: the quadratic curve and the [1,1]/[2,1] amounts are the finding's own PoC
> parameters; they fix the exact `[0.25, 0.5]` magnitude. The bug class
> (proportional `removeLiquidity` that ignores the Well function → invariant broken
> → LP value transferred) and the verbatim vulnerable line are faithful.

---

*Reference: finding **#18433** by **Hans** in the [Cyfrin Beanstalk Wells review (Jun 2023)](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2023-06-16-Beanstalk%20wells.md) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.md)*
