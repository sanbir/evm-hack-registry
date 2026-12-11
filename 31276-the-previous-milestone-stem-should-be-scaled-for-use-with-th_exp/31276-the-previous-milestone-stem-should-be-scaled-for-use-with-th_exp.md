# Beanstalk Silo — legacy milestone stem decimal mismatch
<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th.md -->
<!-- date: 2023-12 -->
> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/state-update
## Key info
| Field | Value |
|---|---|
| Impact | Grown-stalk accounting is understated after upgrade |
| Chain | Local synthetic |
## TL;DR
The upgrade moves gauge points to untruncated precision but leaves historic milestone stems truncated. Stem tip adds those incompatible units and depositors lose accrued grown stalk.
## The vulnerable code
```solidity
tip = milestoneStem + stalkEarnedPerSeason * (currentSeason - milestoneSeason); // @> VULN: legacy truncated milestoneStem is added to untruncated gauge points without multiplying it by 1e6.
```
## Attack walkthrough
The PoC uses a legacy stem of 100 and one season of 1,000,000 points. The unscaled result differs from the correctly scaled value by 99,999,900 units.
## Diagrams
```mermaid
flowchart LR
    L[Legacy 4-decimal stem] --> M[Unscaled addition]
    G[10-decimal gauge point] --> M
    M --> H[Incorrect stem tip]
```
## Remediation
During upgrade multiply every prior milestone stem by `1e6` before calculating untruncated stem tips.
## Fix

**Scale the legacy milestone stem by 1e6 during the upgrade.** The PoC's upgrade step
`seedLegacy()` now multiplies the stored legacy (truncated, 4-decimal) milestone stem by `1e6`, so
it is in the same untruncated precision as `stalkEarnedPerSeason`. The stem-tip formula in
`stemTipForToken()`, the storage layout and the interface are unchanged. This is the fix
Beanstalk shipped in the BIP-39 init script
([commit f7d9fc9, "update milestone stem in init script"](https://github.com/BeanstalkFarms/Beanstalk/commit/f7d9fc96338e54ca0ed4f3acb69fa86b60b3c728)).

```diff
- function seedLegacy() external {milestoneStem=100;stalkEarnedPerSeason=1_000_000;currentSeason=2;milestoneSeason=1;}
+ function seedLegacy() external {milestoneStem=100;stalkEarnedPerSeason=1_000_000;currentSeason=2;milestoneSeason=1;milestoneStem=milestoneStem*1e6;} // FIX: the upgrade scales the legacy (truncated) milestone stem by 1e6 to the untruncated gauge-point precision.
  function stemTipForToken() external view returns(int256 tip){tip = milestoneStem + stalkEarnedPerSeason * (currentSeason - milestoneSeason); } // @> VULN: legacy truncated milestoneStem is added to untruncated gauge points without multiplying it by 1e6.
- function correctTip() external view returns(int256){return milestoneStem*1e6+stalkEarnedPerSeason*(currentSeason-milestoneSeason);}
+ function correctTip() external view returns(int256){return milestoneStem+stalkEarnedPerSeason*(currentSeason-milestoneSeason);} // reference: milestoneStem is already stored untruncated, so it is not scaled again
```

The second change is to the PoC's reference value, not to the protocol: `correctTip()` scaled
the stored stem by `1e6` because it assumed the stem was still truncated. Once the upgrade stores
it untruncated, scaling it again would double-count.

**Why it stops the exploit.** The run seeds a legacy stem of 100 and one season of 1,000,000
untruncated stalk per BDV. On the original code the stem tip is 100 + 1,000,000 = 1,000,100,
99,999,900 units short of the correct 101,000,000. With the fix the stored stem is 100,000,000 and
`stemTipForToken()` returns 101,000,000, the correct value, so the run's
`require(broken != correct)` reverts with `decimal mismatch absent`: no grown stalk is lost.

**Provenance.** Cyfrin's recommendation was to multiply every existing milestone stem by `1e6` in
the upgrade's whitelisted-token loop. Beanstalk shipped exactly that in
`InitBipSeedGauge.init`: `s.ss[token].milestoneStem = int96(s.ss[token].milestoneStem.mul(1e6))`,
a one-time update before the gauge points are set. In this model `seedLegacy()` plays the
upgrade, so the scaling is appended there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th.sol](patch/src/test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th.sol);
[test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th_patch.sol](test/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_legacyStemScaleMismatch` (control, original code) | PASS: correct tip minus stem tip = 99,999,900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `decimal mismatch absent`; after the upgrade the stored stem is 100,000,000 and the stem tip is 101,000,000, no deficit |
| `test_patched_stemTipGrowsAndMatchesLegacyPrecision` (functionality) | PASS: over seasons 2 to 6 the tip grows by 1,000,000 per season (105,000,000 after 5 seasons) and, divided by `1e6`, equals the pre-upgrade 4-decimal formula |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed silo. "Go to the fix" stops on the upgrade step that scales the
legacy stem.
## Sources
- [AuditVault finding #31276](https://github.com/Auditware/AuditVault/blob/main/findings/31276-the-previous-milestone-stem-should-be-scaled-for-use-with-th.md)
- [Beanstalk LibTokenSilo](https://github.com/BeanstalkFarms/Beanstalk/blob/dfb418d185cd93eef08168ccaffe9de86bc1f062/protocol/contracts/libraries/Silo/LibTokenSilo.sol)
