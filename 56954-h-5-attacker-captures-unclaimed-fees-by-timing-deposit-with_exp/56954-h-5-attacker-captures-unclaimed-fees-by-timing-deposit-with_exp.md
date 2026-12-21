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

**Reserve uncompounded fees for shares already outstanding.** Shares minted while fees sit on Burve and cannot compound are marked excluded, and those idle balances are snapshotted. When the idle fees later compound into `totalNominalLiq`, only the snapshotted amount is recorded in `reservedNominalLiq` and paid to non-excluded shares. Rounding leftover after a successful compound, and one-sided dust that is too small to be stuck fees, do not open exclusion, so a later LP still earns fees that accrue after joining. External `mint` / `burn` signatures stay the same; the new accounting is appended after `islandSharesPerOwner`.

```diff
     mapping(address owner => uint256 islandShares) public islandSharesPerOwner;
+    mapping(address => uint256) public excludedSharesOf;
+    uint256 public excludedShares;
+    uint128 public reservedNominalLiq;
+    bool public feeExclusionOpen;
+    uint256 public idleFee0;
+    uint256 public idleFee1;
```

```diff
         compoundV3Ranges();
+        if (totalShares != 0 && _idleFeesSit()) {
+            feeExclusionOpen = true;
+            idleFee0 = token0.balanceOf(address(this));
+            idleFee1 = token1.balanceOf(address(this));
+        }
         ...
         _mint(recipient, shares);
+        if (feeExclusionOpen) {
+            excludedSharesOf[recipient] += shares;
+            excludedShares += shares;
+        }
```

```diff
         totalNominalLiq += compoundedNominalLiq;
+        if (feeExclusionOpen && excludedShares != 0) {
+            uint128 reserved = _liqFromBalances(idleFee0, idleFee1);
+            if (reserved > compoundedNominalLiq) reserved = compoundedNominalLiq;
+            if (reserved != 0) {
+                reservedNominalLiq += reserved;
+                feeExclusionOpen = false;
+                idleFee0 = 0;
+                idleFee1 = 0;
+            }
+        }
```

```diff
-            FullMath_1.mulDiv(shares, uint256(totalNominalLiq), totalShares)
+            FullMath_1.mulDiv(shares, uint256(principalLiq), totalShares)
+        // non-excluded shares also receive reservedNominalLiq
```

**Why it stops the exploit.** The JIT deposit still happens while the 100 token1 fees are idle, and those new shares are marked excluded. After the price re-enters the range, `burn` still compounds the fees, but `reservedNominalLiq` keeps that liquidity for the shares that were already outstanding. The attacker withdraws `239988360746108263666` token1, equal to the fair principal, so `run()` reverts on `require(w1 > fairToken1, "no fee capture")` and the sink receives 0. The honest LP then withdraws `698980802855369669064` token1, matching the no-attacker control.

**Provenance.** Sherlock issue 288 was Sponsor Confirmed and Won't Fix. The finding's mitigation is to add a small weighted big range so some Burve range stays in-range. That does not close this reproduction: with only token1 sitting on the contract, `collectAndCalcCompound` still takes the min of the two token-derived liquidities and compounds ~0. Issue 318 suggested tracking uncompounded fees in a reserve. This patch is that reserve accounting, derived for the audited `Burve.sol`. Exclusion opens only when leftover balances cannot compound; post-compound remainder and one-sided dust do not mark the next mint excluded.

**Verified with Foundry.** The patched copy of the Playground synthetic is [patch/src/test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.sol](patch/src/test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.sol); [test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_patch.sol](test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_capturesUnclaimedFees` (control, original code) | PASS: attacker skims `28368794326241134750` token1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no fee capture`; attacker withdraws the fair `239988360746108263666` token1; sink holds 0 |
| `test_patched_mintBurnAndCompoundStillWork` (functionality) | PASS: in-range mint/burn returns `159571669364166497779` of each token after a 10e18/10e18 fee compound |
| `test_patched_secondLpReceivesLaterFees` (functionality) | PASS: after a 10e18/10e18 compound leaves 86/86 remainder, a second LP is not excluded and later burns `31507828818319850895` of each token |
| `test_patched_oneSidedDustDoesNotExcludeLaterFees` (functionality) | PASS: a 2 wei token1 donation does not exclude the next mint; burn pays `31592893821402891329` of each token |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Burve. "Go to the fix" stops on the `burn` line that prices excluded shares off principal liquidity only.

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
