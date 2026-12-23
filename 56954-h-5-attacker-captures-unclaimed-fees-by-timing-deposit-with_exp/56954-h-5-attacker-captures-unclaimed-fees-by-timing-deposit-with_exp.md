# Burve: an attacker captures unclaimed fees by timing a deposit around range re-entry

> **Vulnerability classes:** jit-liquidity · fee-accounting · frontrun/sandwich · share-inflation
>
> **Reproduction:** deploys the REAL audited Burve single-pool wrapper
> (`single/Burve.sol` at the Sherlock `2025-04-burve` audited commit
> `44cba36e2a0c3cd7b6999459bf7746db92f8cc0a`) with a faithful minimal Uniswap V3
> pool double for the opaque DEX venue (mint/burn amounts use the REAL vendored
> Uniswap `LiquidityAmounts` + `TickMath` math at a settable price) and minimal
> real ERC20s for the opaque tokens. Every line of Burve's fee-compounding and
> share accounting runs unmodified. No mainnet fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.md -->
<!-- date: 2025-04 -->

## Root cause

Burve wraps a set of Uniswap V3 ranges and issues its own share token. Whenever a
user mints or burns, `compoundV3Ranges()` first collects the position's accrued
fees and folds them back into the position as **new liquidity added to
`totalNominalLiq` without minting new shares** — that is how fees are distributed
to shareholders (value-per-share rises).

The amount of fee liquidity that can be compounded is computed by
[`collectAndCalcCompound()`](src/single/Burve.sol#L848-L920), which is **min-gated
by BOTH tokens**:

```solidity
uint256 nominalLiq0 = amount0InUnitLiqX64 > 0 ? (collected0 << 64) / amount0InUnitLiqX64 : type(uint128).max;
uint256 nominalLiq1 = amount1InUnitLiqX64 > 0 ? (collected1 << 64) / amount1InUnitLiqX64 : type(uint128).max;
uint256 unsafeNominalLiq = nominalLiq0 < nominalLiq1 ? nominalLiq0 : nominalLiq1; // @> min of both
```

While the Burve range is **out of the underlying pool's range**, only one token is
usable to add liquidity, so the accrued fees sitting on the *other* token cannot be
compounded: `unsafeNominalLiq` collapses to ~0 and those fees **pile up idle on the
contract**. Because Burve ranges are immutable, this state is common and persistent.

When the pool price moves back into (or through) the range, the stuck-side token
becomes usable and the whole batch of previously-accrued fees compounds **at the
next mint/burn**. An attacker front-runs that moment:

1. JIT-deposit while still out of range — the deposit-time compound is gated to
   zero, so the attacker mints shares at the *un-inflated* `totalNominalLiq`.
2. Push the pool price back into the usable zone (a swap).
3. Immediately withdraw — the withdraw-time compound now converts the stuck fees
   into liquidity, inflating value-per-share, and the attacker redeems a pro-rata
   slice of fees **it was never an LP for**. Honest LPs who were present while the
   fees accrued are diluted by exactly that slice.

```mermaid
flowchart LR
    A["Honest LPs hold shares;<br/>fees accrue on token1"] --> B["Range goes out of bounds<br/>token1 fees STUCK (min-gate=0)"]
    B --> C["Attacker JIT-deposits<br/>(gated: shares at old value)"]
    C --> D["Attacker swaps pool<br/>price re-enters range"]
    D --> E["Withdraw compounds the<br/>stuck fees into totalNominalLiq"]
    E --> F["Attacker withdraws inflated share<br/>= siphons pro-rata slice of fees"]
```

Vulnerable source: [`src/single/Burve.sol`](src/single/Burve.sol) — `collectAndCalcCompound()` / `compoundV3Ranges()`.

## Exploit walkthrough (real numbers, from the test)

State: a single range `[-60, 60]`, dead shares + honest LP `alice` holding 100,000
nominal-liq of shares, and **100 token1 of accrued fees** stuck on the contract
because the pool price is below the range (only token0 is usable).

1. Attacker JIT-deposits 40,000 nominal-liq (pays only token0, since below range).
   The deposit-time compound is gated — `totalNominalLiq` rises by exactly the
   attacker's own 40,000 and the 100 token1 fees stay idle on the contract.
2. Attacker pushes the pool price above the range (a swap).
3. Attacker withdraws. The withdraw-time compound converts the 100 token1 fees into
   liquidity, and the attacker redeems **28.37 token1 more than the fair (no-fee)
   value of its shares** — i.e. it captures **28.4%** (`40k / 141k` of total shares)
   of fees it never earned.

Controls proving the harm is the timing, not the setup:

- **No timing** (attacker withdraws while still out of range): captures **0** token1.
- **Honest-LP loss**: with an identical fee setup and identical price path, the
  honest LP `alice` withdraws **28.09 token1 less** when the attacker is present —
  matching the attacker's skim (the small remainder goes to the dead shares).

## Fix

**Price new shares against the fees that did not compound.** `mint()` now divides by `totalNominalLiq` plus the nominal-liquidity value of the token balances still on Burve after `compoundV3Ranges()`. The new `idleBalancesNominalLiq()` values those balances at the current pool price, in the same units as one unit of compounded liquidity (`getCompoundAmountsPerUnitNominalLiqX64`). `burn`, compounding, storage layout and the external interface are unchanged.

```diff
         // compound v3 ranges
         compoundV3Ranges();
+        // FIX: balances that could not compound belong to the shares already outstanding.
+        uint256 idleNominalLiq = idleBalancesNominalLiq();
 ...
             shares = FullMath_1.mulDiv(
                 mintNominalLiq,
                 totalShares,
-                totalNominalLiq
+                uint256(totalNominalLiq) + idleNominalLiq
             );
```

```diff
+    function idleBalancesNominalLiq() internal view returns (uint256) {
+        uint256 idle0 = token0.balanceOf(address(this));
+        uint256 idle1 = token1.balanceOf(address(this));
+        if (idle0 == 0 && idle1 == 0) return 0;
+        if (idle0 > type(uint128).max) idle0 = type(uint128).max;
+        if (idle1 > type(uint128).max) idle1 = type(uint128).max;
+
+        (uint160 sqrtRatioX96, , , , , , ) = pool.slot0();
+        (
+            uint256 amount0InUnitLiqX64,
+            uint256 amount1InUnitLiqX64
+        ) = getCompoundAmountsPerUnitNominalLiqX64();
+
+        // value in token1: amount0 * price + amount1, price = (sqrtRatioX96 / 2^96)^2
+        uint256 idleValue = FullMath_1.mulDiv(
+            FullMath_1.mulDiv(idle0, sqrtRatioX96, 1 << 96),
+            sqrtRatioX96,
+            1 << 96
+        ) + idle1;
+        uint256 unitValueX64 = FullMath_1.mulDiv(
+            FullMath_1.mulDiv(amount0InUnitLiqX64, sqrtRatioX96, 1 << 96),
+            sqrtRatioX96,
+            1 << 96
+        ) + amount1InUnitLiqX64;
+        if (unitValueX64 == 0) return 0;
+
+        return FullMath_1.mulDiv(idleValue, UNIT_NOMINAL_LIQ_X64, unitValueX64);
+    }
```

The patched copy also changes one line of the PoC harness, not of Burve. `run()` took its "fair" reference as `bobShares * totalNominalLiq / totalShares`. That equals the 40,000 nominal liquidity the attacker paid for only while `mint` ignores the idle fees. Under the fix it would understate what the shares cost and report part of the attacker's own deposit as a skim. The harness now uses the 40,000 directly. On the original code both give the same value, and the calls are unchanged.

```diff
-        uint128 tNL0 = burve.totalNominalLiq();
-        uint256 tS0 = burve.totalShares();
-        uint128 fairLiq = uint128((bobShares * tNL0) / tS0);
+        uint128 fairLiq = 40_000e18;
```

**Why it stops the exploit.** The JIT deposit still lands while the 100 token1 of fees sit idle. They are now worth about 16,971 nominal liquidity at the mint price, so the 40,000-liquidity deposit gets `34245939394169067471761` shares instead of 40,000e18. When the price re-enters the range and the withdraw-time compound turns the 100 token1 into liquidity, the attacker gets back only what it paid for: it deposited `239988360746108263667` token0 and withdraws `239528474991015026653` token1, a net loss of `459885755093237014` (token0 + token1 counted together). The honest LP then withdraws `699436135286155052244` token1, more than the `698980802855369669060` she gets when nobody mints in between. At the mint price the idle balances are never worth less than the liquidity they can later compound into, so the same holds for any later price. A second mint after the price returns does not help either: JIT 40,000 / 1,000,000, then mint 1,000,000, then burn everything leaves the attacker `459885755093237014` / `1624556741868903763` short, and the honest LP at `699436135286155052244` / `700589274877022049025` token1. In the Playground, `run()` now reverts at its own check with `no fee capture`: the burn returns `239528474991015026653` token1, less than the `239988360746108263666` token1 that the 40,000 nominal liquidity it paid for is worth at the withdraw price, so the sink receives nothing.

**Provenance.** Sherlock issue 288 was acknowledged as Won't Fix; no fix commit exists. The finding's mitigation is to add a small weighted wide range so some Burve range stays in range. That does not close this reproduction: with only token1 on the contract, `collectAndCalcCompound` still takes the min of the two token-derived liquidities and compounds ~0. This patch is derived: it fixes the share price at mint, where the root cause is. Idle balances count as an asset of the shares that earned them, so a new depositor pays for them.

**Verified with Foundry.** The patched copy of the Playground synthetic is [patch/src/test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.sol](patch/src/test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.sol); [test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_patch.sol](test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_capturesUnclaimedFees` (control, original code) | PASS: attacker skims `28368794326241134750` token1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no fee capture`, sink gets 0; the same mint / price move / burn done step by step leaves the attacker `459885755093237014` token0 + token1 poorer, and the honest LP gets `699436135286155052244` token1 (no-attacker run: `698980802855369669060`) |
| `test_patched_secondMintVariantGainsNothing` (JIT, price move, second mint, burn all) | PASS: attacker net loss `459885755093237014` (40,000 JIT) and `1624556741868903763` (1,000,000 JIT); honest LP at or above the no-attacker payout |
| `test_patched_mintBurnAndCompoundStillWork` (functionality) | PASS: a 10,000 in-range LP earns a 10e18/10e18 fee batch and burns `31592893821402891329` of each token, the same as the original code |
| `test_patched_secondLpReceivesLaterFees` (functionality) | PASS: after a compound leaves 86/86 wei, a second LP still earns the next batch: `31507828818319850881` of each token (original code: `31507828818319850895`) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Burve. "Go to the fix" stops on the `mint` line that prices the 40,000 deposit against `totalNominalLiq` plus the idle fees.

## Reproduction

```bash
cd 56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_exp
forge test -vv
```

Expected: `3 passed`. See [`test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_exp.sol`](test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_exp.sol):
`test_attacker_capturesUnclaimedFees` (skim = 28.37 token1), `test_control_noTiming_noCapture`
(0 capture), and `test_honestLP_losesExactlyAttackerSkim` (honest LP loss == attacker skim).

## Sources

- [AuditVault finding #56954](https://github.com/Auditware/AuditVault/blob/main/findings/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.md)
- [Sherlock 2025-04-burve issue #288](https://github.com/sherlock-audit/2025-04-burve-judging/issues/288)
- [Audited `Burve.sol`](https://github.com/sherlock-audit/2025-04-burve/blob/44cba36e2a0c3cd7b6999459bf7746db92f8cc0a/Burve/src/single/Burve.sol#L848-L920)
