# Lucidly — addToken updates supply with the old amplification

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/price-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit_exp.sol](test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — after the token is added, `totalSupply` is short by **4.187399816552179222 LP**, the share price is high by **0.008052482328780901**, and a depositor of 100 is minted **103.979436279176422035 LP** instead of **99.792036462624242813 LP** |
| **Protocol** | Lucidly `Pool.addToken` |
| **Vulnerable code** | `_calculateSupply` is called with stored `amplification`, not `amplification_` |
| **Bug class** | Supply and the LP mint use the pre-update amplification |
| **Finding** | Pashov Audit Group — Lucidly, July 2024 · id 36353, H-13 |
| **Report** | [Lucidly security review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.md) |
| **Status** | Fixed by passing `amplification_` into `_calculateSupply`. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`addToken` takes the new amplification and is supposed to recompute the pool invariant with it, the same way yETH `add_asset` passes `_amplification` into `_calc_supply`. The Lucidly call passes the stored `amplification` instead.

On a four-asset pool at amplification `256e18`, adding a fifth asset with amplification `3125e18` should move supply from **498.807286459472473015** to **524.598714666764808847**. The bug stops at **520.411314850212629625**. Supply is short by **4.187399816552179222 LP**. Assets per LP are **1.008817420026903351** instead of **1.000764937698122450**.

A later deposit of 100 is minted `newInvariant - storedSupply`. The depositor receives **103.979436279176422035 LP**. The same deposit against the corrected supply mints **99.792036462624242813 LP**. The extra **4.187399816552179222 LP** is exactly the amount the adder was under-minted.

`run()` does not warp. Nothing in the path reads `block.timestamp`.

## The vulnerable code

```solidity
(__supply, _virtualBalanceProd) = _calculateSupply(
    _numTokens,
    _virtualBalanceSum,
    amplification, // @> VULN: old amplification, not amplification_
    _virtualBalanceProd,
    _virtualBalanceSum,
    true
);
```

The iteration is the yETH step `D' = (A * sigma - D * pi) / (A - 1)`. `A` is the third argument. The stored value is still `256e18`. `amplification_` is `3125e18`, and it is written to storage only after this call returns.

The fixed call passes `amplification_`. The control pool does that and the depositor receives the smaller, fair mint.

## Root cause

The new amplification is an input of `addToken` because adding an asset changes `A f^n` even when the economic amplification is meant to stay put. The supply update ignores that input and solves the invariant at the previous `A f^n`. The LP minted to the adder, the stored supply, and every later mint that subtracts that supply are then off by the same gap.

## Preconditions

- The pool already has supply. Here that is four virtual balances, 100, 50, 150 and 200, at amplification `256e18`.
- The added asset's virtual balance is 25, and the new amplification is `3125e18`.
- Weights are equal and `weight * n = 1`, so the product power is the identity. Rates are 1, so a token amount is its virtual balance. Neither simplification removes the amplification input.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Seed the four-asset pool. Supply is **498.807286459472473015 LP**, minted to the genesis LP.
2. `addToken(25 ether, 3125 ether, adder)` pushes the new balance and calls `_calculateSupply` with the stored amplification `256e18`.
3. Stored supply becomes **520.411314850212629625**. The adder receives **21.604028390740156610 LP** instead of **25.791428207292335832 LP**.
4. Storage amplification is then overwritten with `3125e18`. A quote at that amplification on the same balances is **524.598714666764808847**. The share price is high by **0.008052482328780901**.
5. The depositor adds 100 of the first asset. The mint is the new invariant minus the short supply, so the depositor receives **103.979436279176422035 LP** instead of **99.792036462624242813 LP**.

Control: the same seed and the same `addToken` arguments, with `amplification_` passed into `_calculateSupply`. Supply is **524.598714666764808847**. The depositor receives **99.792036462624242813 LP**, and the adder receives **25.791428207292335832 LP**.

## Diagrams

```mermaid
flowchart TD
  A["Four assets sit at amplification 256e18"] --> B["addToken is called with amplification 3125e18"]
  B --> C["Supply is solved with the stored 256e18"]
  C --> D["totalSupply is 520.411 LP and short by 4.187"]
  D --> E["Share price is 1.0088 instead of 1.0008"]
  E --> F["Depositor of 100 is minted 103.979 LP"]
  F --> G["Fair mint at the new amplification is 99.792 LP"]
```

## Impact

The adder is under-minted by **4.187399816552179222 LP**. The next depositor is over-minted by that same amount: **103.979436279176422035 LP** instead of **99.792036462624242813 LP**. Until the next deposit, `totalSupply` is short by **4.187399816552179222** and each LP claims **0.008052482328780901** too much of the virtual balances.

## Remediation

Pass `amplification_` into `_calculateSupply` before writing it to storage, matching yETH `add_asset`.

## Fix

**Solve the supply in addToken with the new amplification.** The supply update in `addToken`
passes `amplification_`, the amplification of the new pool state, to `_calculateSupply` instead
of the stored `amplification`. That one argument is the only code change. The storage layout, the
interface and the order of writes are the same: `amplification_` is still written to storage after
the supply update, as in yETH `add_asset`.

```diff
         uint256 prev = supply;
         uint256 __supply;
-        // @> VULN: amplification_ is the new pool state, but the supply update reads amplification
-        (__supply, _virtualBalanceProd) = _calculateSupply(_numTokens, _virtualBalanceSum, amplification, _virtualBalanceProd, _virtualBalanceSum, true);
-        // FIX: pass amplification_ into _calculateSupply
+        // FIX: amplification_ is the new pool state, so the supply update is solved with it
+        (__supply, _virtualBalanceProd) = _calculateSupply(_numTokens, _virtualBalanceSum, amplification_, _virtualBalanceProd, _virtualBalanceSum, true);
+        // (amplification_ is written to storage only after the supply update, as in yETH add_asset)
         amplification = amplification_;
         supply = __supply;
         lp.mint(receiver, __supply - prev);
```

**Why it stops the exploit.** The harm comes from the short supply after the add: 520.411 LP
instead of the 524.599 LP invariant at `3125e18`. The next deposit is minted the new invariant
minus that short supply. With the fix, `addToken` stores 524.599 LP and mints the adder 25.791 LP
instead of 21.604 LP. `quoteSupply(3125e18)` returns the same value, so there is no shortfall and no
share-price gap. The deposit of 100 mints the fair 99.792 LP instead of 103.979 LP. The run requires
the supply to be short by 4.187 LP. The gap is 0, so that `require` reverts with `supply`, the
whole run is rolled back and the depositor holds 0 LP.

**Provenance.** This is the Pashov Audit Group recommendation for H-13 ("Change `amplification` to
`amplification_`"). yETH `add_asset` does the same: it passes `_amplification` into `_calc_supply`
([yearn/yETH Pool.vy#L868](https://github.com/yearn/yETH/blob/8d831fd6b4de9f004d419f035cd2806dc8d5cf7e/contracts/Pool.vy#L868)).
The report lists a fixes-review commit, `lucidlyfi/lucidly-core-v1@f36389e`, but that repository is
not public. The change Lucidly shipped, and the "Fixed" status in Key info above, could not be
checked against code.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.sol](patch/src/test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.sol);
[test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit_patch.sol](test/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_supply_and_deposit_shares_are_wrong` (control, original code) | PASS: supply short by 4.187 LP, adder minted 21.604 LP, depositor minted 103.979 LP |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `supply`; depositor holds 0 LP. Replayed outside the run: supply 524.599 LP equals the quote at `3125e18`, adder 25.791 LP, depositor 99.792 LP |
| `test_patched_addTokenKeepsSupplyConsistent` (functionality) | PASS: with the amplification unchanged the result equals the quote at `256e18`; with `3125e18` the stored supply equals the invariant, the adder is minted the increase, and a later deposit mints 99.792 LP with LP `totalSupply` equal to the stored supply |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on the `_calculateSupply` call that now
receives `amplification_`.

## Sources

- [AuditVault finding 36353](https://github.com/Auditware/AuditVault/blob/main/findings/36353-h-13-incorrect-supply-update-when-adding-token-pashov-audit.md)
- [Pashov Lucidly security review, H-13](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)
- Audited tree cited by the report: [lucidlyfi/lucidly-core-v1@f00c45bbadc836b9eaa94717a0b3aa017e792588](https://github.com/lucidlyfi/lucidly-core-v1/tree/f00c45bbadc836b9eaa94717a0b3aa017e792588) `src/Pool.sol`
- Correct argument: [yearn/yETH Pool.vy@8d831fd](https://github.com/yearn/yETH/blob/8d831fd6b4de9f004d419f035cd2806dc8d5cf7e/contracts/Pool.vy#L868) passes `_amplification` into `_calc_supply`

### Taxonomy

- `severity/high`
- `vuln/logic/state-update`
- `vuln/logic/price-calculation`
