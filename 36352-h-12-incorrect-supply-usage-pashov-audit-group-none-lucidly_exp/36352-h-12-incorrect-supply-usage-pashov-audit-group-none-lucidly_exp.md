# Lucidly — removeLiquidity prices the burn with totalSupply

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly_exp.sol](test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.md -->
<!-- date: 2024-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — burning **50 LP** pays **20** of each token instead of **25**. The stored product is **1.5625e18** instead of **1e18**, high by **0.5625e18** |
| **Protocol** | Lucidly `Pool.removeLiquidity` |
| **Vulnerable code** | product update reads `totalSupply()` after `_burn` |
| **Bug class** | Circulating LP is used where the invariant `supply` belongs |
| **Finding** | Pashov Audit Group — Lucidly, July 2024 · id 36352, H-12 |
| **Report** | [Lucidly security review](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.md) |
| **Status** | Fixed by using `supply`, matching yETH. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Lucidly keeps two supplies. `supply` is the pool invariant. `totalSupply` is the LP token in circulation. The report says they match only after `_calculateSupply` and `_updateSupply`, and that `removeLiquidity` reads `totalSupply` anyway.

On a two-asset pool the invariant supply is **200 LP** and **250 LP** are outstanding. Each virtual balance is **100**. Burning **50 LP** snapshots `totalSupply` (**250**) as the payout base, then reads `totalSupply` again (**200**) inside the product. The withdrawer receives **20** of each token. The fair burn, using `supply` the way yETH does, pays **25** of each and stores a product of **1e18**. The stored product here is **1.5625e18**.

`run()` does not warp. Nothing in the path reads `block.timestamp`.

## The vulnerable code

```solidity
uint256 _prevSupply = lp.totalSupply();
lp.burn(msg.sender, lpAmount);
// @> VULN: totalSupply() after the burn, not the invariant supply
uint256 _ts = lp.totalSupply();
uint256 _base = FixedPointMathLib.rawDiv(FixedPointMathLib.rawMul(_ts, __weight), vb);
```

The audited expression is the same read, inlined:

```solidity
_virtualBalanceProd = FixedPointMathLib.rawDiv(
    FixedPointMathLib.rawMul(
        _virtualBalanceProd,
        _powDown(
            FixedPointMathLib.rawDiv(FixedPointMathLib.rawMul(totalSupply(), __weight), vb),
            FixedPointMathLib.rawMul(__weight, _numTokens)
        )
    ),
    PRECISION
);
```

yETH `remove_liquidity` sets `supply = prev_supply - lp_amount` and uses that `supply` in the product. The payout divides by `prev_supply`, the invariant, not by `token.totalSupply()`.

## Root cause

`_burn` changes `totalSupply` immediately and does not change `supply`. The product is documented against the invariant. Reading the circulating supply after the burn feeds a different number into `supply * weight / balance`, so the stored product and the token amounts diverge from the yETH formula.

## Preconditions

- Two assets, virtual balances **100** and **100**, equal weights. `weight * n = 1`, so the power is the identity. Rates are 1.
- Invariant `supply` is **200 LP**. LP `totalSupply` is **250**. That gap is the unsynced state the report describes.
- The withdrawer burns **50 LP**.
- No timestamp change happens inside `run()`.

## Attack walkthrough

1. Seed the pool. `supply` is **200**. The withdrawer is minted **250 LP**.
2. `removeLiquidity(50)` sets `_prevSupply` to `totalSupply()`, which is **250**, then burns.
3. Each token pays `100 * 50 / 250 = 20`. The fair payout is `100 * 50 / 200 = 25`.
4. The product reads the post-burn `totalSupply` of **200** against a remaining balance of **80**. The base is **1.25e18**. After both tokens the stored product is **1.5625e18**.
5. The fair path reduces `supply` from **200** to **150**, pays **25**, and stores a product of **1e18**.

The withdrawer is short **5** of each token. The product is high by **0.5625e18**. The invariant `supply` is left at **200** instead of **150**.

Control: the same seed and the same **50 LP** burn, with `_prevSupply = supply` and the product reading the updated `supply`. The withdrawer receives **25** of each token, `supply` is **150**, and the product is **1e18**.

## Diagrams

```mermaid
flowchart TD
  A["supply is 200 LP and totalSupply is 250 LP"] --> B["removeLiquidity burns 50 LP"]
  B --> C["Payout divides by totalSupply 250"]
  C --> D["Each token pays 20 instead of 25"]
  D --> E["Product reads the post-burn totalSupply"]
  E --> F["Stored product is 1.5625e18 instead of 1e18"]
```

## Impact

The withdrawer loses **5** of token0 and **5** of token1 on a **50 LP** burn: **20** received against a fair **25**. The stored product is **1.5625e18** rather than **1e18**, so the next swap that reads it is priced **0.5625e18** high. `supply` remains **200** while the corrected update would store **150**.

## Remediation

Snapshot and update the invariant `supply` before the product, and use that value in the product. Do not read `totalSupply()` unless the two supplies have just been synced. This matches yETH `remove_liquidity`.

## Fix

**Price the burn and the product with the invariant supply.** `removeLiquidity` snapshots
`supply` instead of `lp.totalSupply()`, lowers `supply` by the burned LP before the loop, and the
product's base reads that updated `supply`. That is the whole change: the storage layout, the
interface and the payout formula `prev * lpAmount / _prevSupply` are as before.

```diff
     function removeLiquidity(uint256 lpAmount, address receiver) external virtual returns (uint256) {
         uint256 _numTokens = numTokens;
-        uint256 _prevSupply = lp.totalSupply();
+        uint256 _prevSupply = supply; // FIX: the invariant supply, not the circulating LP
+        supply = _prevSupply - lpAmount; // FIX: update the invariant supply first, as yETH does
         lp.burn(msg.sender, lpAmount);
         uint256 _virtualBalanceProd = PRECISION;
         for (uint256 i; i < _numTokens; ++i) {
@@
             virtualBalances[i] = vb;
             if (i == 0) paid0 = dvb;
-            // @> VULN: totalSupply() after the burn, not the invariant supply
-            uint256 _ts = lp.totalSupply();
+            uint256 _ts = supply; // FIX: the product reads the updated invariant supply
             uint256 _base = FixedPointMathLib.rawDiv(FixedPointMathLib.rawMul(_ts, __weight), vb);
```

**Why it stops the exploit.** The harm comes from two `totalSupply()` reads: 250 LP as the payout
base and the post-burn 200 LP in the product. With the fix the payout base is the invariant 200 LP,
so a 50 LP burn pays `100 * 50 / 200 = 25` of each token, and the product reads the updated
invariant 150 LP against a remaining balance of 75, so the base is 1e18 and the stored product is
1e18 instead of 1.5625e18. `supply` ends at 150. The run's own check that `supply` was left at 200
(`require(pool.supply() == 200 ether, "supply not updated")`) reverts and the run is rolled back.
Replaying the same seed and burn outside `run()` pays 25 token0 and 25 token1 and stores 1e18.

**Provenance.** Pashov Audit Group's recommendation for H-12: use `supply` wherever the invariant
is meant, as yETH does. The patch follows yETH `remove_liquidity` at the commit the finding links
([yearn/yETH Pool.vy@8d831fd, L537-L561](https://github.com/yearn/yETH/blob/8d831fd6b4de9f004d419f035cd2806dc8d5cf7e/contracts/Pool.vy#L537-L561)):
`prev_supply = self.supply`, `supply = prev_supply - _lp_amount`, and the product uses `supply`.
The report lists a fixes-review commit (`f36389e`) of `lucidlyfi/lucidly-core-v1`, but that
repository is not public, so the change Lucidly shipped could not be checked; the "Fixed by using
`supply`" status in Key info above is likewise unverified here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.sol](patch/src/test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.sol);
[test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly_patch.sol](test/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_remove_pays_short_and_product_is_high` (control, original code) | PASS: 20 of each token paid instead of 25; product 1.5625e18; `supply` left at 200 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `supply not updated`; the same seed and 50 LP burn pay 25 token0 and 25 token1, product 1e18, `supply` 150 |
| `test_patched_removalsPayProRataAndMatchYeth` (functionality) | PASS: burns of 50 then 30 LP pay 25 then 15 of each token, product stays 1e18, `supply` 120; identical to the yETH-style `PoolFixed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops where `supply` is lowered
to 150 before the loop; the product then reads that value instead of `totalSupply()`.

## Sources

- [AuditVault finding 36352](https://github.com/Auditware/AuditVault/blob/main/findings/36352-h-12-incorrect-supply-usage-pashov-audit-group-none-lucidly.md)
- [Pashov Lucidly security review, H-12](https://github.com/pashov/audits/blob/master/team/md/Lucidly-security-review.md)
- Audited tree: [lucidlyfi/lucidly-core-v1@f00c45bbadc836b9eaa94717a0b3aa017e792588](https://github.com/lucidlyfi/lucidly-core-v1/tree/f00c45bbadc836b9eaa94717a0b3aa017e792588) `src/Pool.sol`
- Correct supply input: [yearn/yETH Pool.vy@8d831fd](https://github.com/yearn/yETH/blob/8d831fd6b4de9f004d419f035cd2806dc8d5cf7e/contracts/Pool.vy#L561)

### Taxonomy

- `severity/high`
- `vuln/logic/price-calculation`
- `vuln/logic/state-update`
