# Lido — an uncapped share burn can be taken by a fresh deposit

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd.md -->
<!-- date: 2022-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Lido |
| **Finding** | MixBytes, AuditVault 28161 |
| **Vulnerable code** | `processLidoOracleReport` calls `burnShares` for the full request |
| **Harm** | A 100000 deposit becomes worth 122222. The depositor keeps 22222. The 4 bps cap leaves an excess of 40. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`SelfOwnedStETHBurner.processLidoOracleReport` burns every requested share in one report. Burning shares does not reduce pooled ether, so the stETH rate jumps. A searcher who holds nothing beforehand can submit in front of that report and keep the jump. Here 200000 shares are burned, a 100000 deposit is worth 122222, and 22222 stays after principal is returned. LIP-6 caps one run at 4 basis points. That cap burns 440 shares and the excess is 40.

## The vulnerable code

`SelfOwnedStETHBurner.sol` L252. The counters are zeroed and then the whole sum is burned. There is no `maxBurnAmountPerRunBasisPoints`.

```solidity
if (memNonCoverSharesBurnRequested > 0) {
    totalNonCoverSharesBurnt += memNonCoverSharesBurnRequested;
    nonCoverSharesBurnRequested = 0;
}

// @> VULN: the whole requested amount is burned in this report. No per-run cap.
ILido(LIDO).burnShares(address(this), burnAmount);
```

## Root cause

`burnShares` decreases `totalShares` and leaves `totalPooledEther` unchanged. Every share outstanding at that moment is worth more stETH. The report does not limit how large that rebase is, so arriving in the same transaction as the report is enough. The searcher does not need a position from before the report.

## Preconditions

The burner already holds 200000 shares and `coverSharesBurnRequested` is 200000. The pool starts at 1000000 shares and 1000000 pooled ether. The caller of the report is the oracle. The searcher submits 100000 in the same call, before the burn.

## Attack walkthrough

1. The searcher's stETH balance is 0. The burn is already requested.
2. `submit` of 100000 mints 100000 shares at a rate of 1. Total shares are 1100000. Pooled ether is 1100000.
3. The oracle calls `processLidoOracleReport`.
4. `burnShares` destroys 200000 shares. Total shares are 900000. Pooled ether stays 1100000.
5. The 100000 shares are worth `100000 * 1100000 / 900000 = 122222`.
6. The excess over the 100000 principal is 22222.
7. Shares worth the principal are transferred out. 22222 stETH remains.

Control uses the LIP-6 quota, 4 basis points of total shares: `1100000 * 4 / 10000 = 440`. The same deposit is then worth 100040. The excess is 40, not 22222.

## Diagrams

```mermaid
flowchart TD
    A["Burner already has 200000 shares requested"] --> B["Searcher submits 100000 and receives 100000 shares"]
    B --> C["Oracle calls processLidoOracleReport"]
    C --> D["VULN: burnShares destroys all 200000"]
    D --> E["The deposit is worth 122222"]
    E --> F["Searcher keeps 22222. The 4 bps cap keeps 40"]
```

## Impact

A depositor who was not in the pool takes 22222 of the positive rebase caused by burning 200000 shares. Existing holders share a smaller rate increase. With the 4 bps cap the same deposit extracts 40.

## Remediation

Cap the shares burned in one `processLidoOracleReport`, as LIP-6 does with `maxBurnAmountPerRunBasisPoints`. The initial value discussed there is 4 basis points, so one report cannot move the rate enough to pay for a sandwich.

## Fix

**Cap each oracle report at 4 basis points of total shares.** `processLidoOracleReport` now burns at most `maxBurnAmountPerRunBasisPoints` of `totalShares`, cover requests first, and leaves the unburned remainder requested. The quota is one new state variable appended after the existing counters, defaulting to 4. The constructor and the report's external arguments are unchanged. This is the limit Lido shipped ([commit 3d6a3f5](https://github.com/lidofinance/lido-dao/commit/3d6a3f527e27a87e33c97726cce7de1ae7262d9f)).

```diff
     uint256 public totalNonCoverSharesBurnt;
+    uint256 public maxBurnAmountPerRunBasisPoints = 4;

+        // FIX: LIP-6 quota. Cover is filled first; the unburned request stays.
+        uint256 maxSharesToBurnNow = Lido(LIDO).totalShares() * maxBurnAmountPerRunBasisPoints / 10000;
+        if (burnAmount > maxSharesToBurnNow) burnAmount = maxSharesToBurnNow;
+        if (memCoverSharesBurnRequested > burnAmount) memCoverSharesBurnRequested = burnAmount;
+        memNonCoverSharesBurnRequested = burnAmount - memCoverSharesBurnRequested;
+
         if (memCoverSharesBurnRequested > 0) {
             totalCoverSharesBurnt += memCoverSharesBurnRequested;
             uint256 coverStETHBurnAmountRequested = ILido(LIDO).getPooledEthByShares(memCoverSharesBurnRequested);
             emit StETHBurnt(true, coverStETHBurnAmountRequested, memCoverSharesBurnRequested);
-            coverSharesBurnRequested = 0;
+            coverSharesBurnRequested -= memCoverSharesBurnRequested;
         }
         if (memNonCoverSharesBurnRequested > 0) {
             totalNonCoverSharesBurnt += memNonCoverSharesBurnRequested;
             uint256 nonCoverStETHBurnAmountRequested =
                 ILido(LIDO).getPooledEthByShares(memNonCoverSharesBurnRequested);
             emit StETHBurnt(false, nonCoverStETHBurnAmountRequested, memNonCoverSharesBurnRequested);
-            nonCoverSharesBurnRequested = 0;
+            nonCoverSharesBurnRequested -= memNonCoverSharesBurnRequested;
         }

-        // @> VULN: the whole requested amount is burned in this report. No per-run cap.
         ILido(LIDO).burnShares(address(this), burnAmount);
```

**Why it stops the exploit.** The searcher submits 100000, then the oracle burns the pending 200000 shares. The quota is `1100000 * 4 / 10000 = 440`, so `burnShares` destroys 440 shares and `coverSharesBurnRequested` stays at 199560. The 100000 shares are worth 100040. The exploit requires 122222, so `run()` reverts with `worth 122222`. The deposit and the burn roll back: the searcher holds no stETH, pooled ether stays 1000000, and the 200000 request is unchanged.

**Provenance.** MixBytes recommended a limit on the amount burned. Lido implemented that limit in commit 3d6a3f5 (the commits named in the report are [6bed77d](https://github.com/lidofinance/lido-dao/commit/6bed77d393c79eceb51eee6e69b8f41bd41ae151), [b076c6c](https://github.com/lidofinance/lido-dao/commit/b076c6cf0f43ec44ff08a868560528c2376fb9d5), and [f3d8950](https://github.com/lidofinance/lido-dao/commit/f3d8950a3e52ea994015f7294d69462336c30399)): each report burns at most `maxBurnAmountPerRunBasisPoints` of total shares, cover first, and the shipped default is 4 basis points, the value [LIP-6](https://github.com/lidofinance/lido-improvement-proposals/blob/develop/LIPS/lip-6.md) names. The real setter is voting-only and the real constructor takes the quota. This model has no voting address, and the exploit deploys the burner, so a constructor argument or an open setter would let the attacker set the quota to 10000. The patch keeps the shipped default of 4 and does not add that setter. `totalShares()` is this model's `getTotalShares()`.

**Verified with Foundry.** The patched copy is [patch/src/test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd.sol](patch/src/test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd.sol); [test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd_patch.sol](test/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd_patch.sol) runs the same `Exploit` against it.

```bash
cd 28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_uncapped_burn_pays_a_fresh_depositor` (control, original code) | PASS: share value 122222, excess kept 22222 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `worth 122222`; the 200000 request and the searcher's 0 stETH are unchanged |
| `test_patched_requestUnderTheCapBurnsInFull` (a request under the quota) | PASS: 100 shares on a 1000000 pool burn in full; a second report burns nothing more |
| `test_patched_overCapLeavesTheRemainder` (the same deposit, patched report) | PASS: first report burns 440, the deposit is worth 100040, 199560 stays requested; the next report burns 439 |
| `test_patched_coverIsFilledBeforeNonCover` (cover before non-cover) | PASS: of a 400 cap, cover takes 100 and non-cover 300; a non-cover-only request burns 400 and leaves 600 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed burner. "Go to the fix" stops on the line that cuts `burnAmount` from 200000 to 440.

## How to reproduce

```bash
cd 28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/28161-possibility-of-taking-burned-shares-mixbytes-none-lido-markd.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Lido/In-protocol%20Coverage/README.md
- Audited file: `contracts/0.8.9/SelfOwnedStETHBurner.sol` at `ee1991b3bbea2a24b042b0a4433be04301992656` L252
- Cap: https://github.com/lidofinance/lido-improvement-proposals/blob/develop/LIPS/lip-6.md
