# Elytra: static strategy-allocation tracker mis-reports vault TVL

> **Vulnerability classes:** vuln/accounting · vuln/logic · vuln/frontrun
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the audited `getTotalAssetTVL` view and the allocation/deallocation tracker updates are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md -->

## Root cause

Elytra tracks how many assets sit inside its restaking strategies with a static storage counter, `assetsAllocatedToStrategies[asset]`, and sums that counter into `getTotalAssetTVL()`. The counter is only bumped on allocate (`+= amount`) and decremented on deallocate by the *tokens actually withdrawn* (`-= withdrawn`) — it is never reconciled against the strategy's real balance, so yield that grows inside the strategy is invisible to it. The vulnerable accounting, reproduced verbatim from the finding:

```solidity
function getTotalAssetTVL(address asset) public view returns (uint256 totalTVL) {
    uint256 poolBalance = IERC20(asset).balanceOf(address(this));
    uint256 strategyAllocated = assetsAllocatedToStrategies[asset];
    uint256 unstakingVaultBalance = _getUnstakingVaultBalance(asset);

    return poolBalance + strategyAllocated + unstakingVaultBalance;
}
```

```solidity
// Called during allocation
assetsAllocatedToStrategies[asset] += amount;

// Called during deallocation
uint256 withdrawn = IElytraStrategy(strategy).withdraw(asset, amount);
if (withdrawn <= assetsAllocatedToStrategies[asset]) {
@>  assetsAllocatedToStrategies[asset] -= withdrawn;
} else {
    assetsAllocatedToStrategies[asset] = 0;
}
```

`strategyAllocated` is a manually-maintained mirror, not a live balance. Once the strategy's real holdings and the counter diverge (yield, realized P&L, or slashing), `getTotalAssetTVL()` reports a number that no longer matches the assets the protocol actually controls — and `elyAsset` is priced off that number.

## Why it's exploitable here

Following the finding's worked example with a 6-decimal asset (USDC):

1. Depositors fund the vault with `100`. The operator allocates all `100` to a strategy → counter `= 100`, strategy holds `100`, pool `= 0`.
2. The strategy accrues `+20` of yield → strategy now holds `120`, but the counter is still `100`.
3. The operator deallocates `60`. `withdraw` returns `60`, so the branch runs `counter -= 60 => 40`; the strategy still holds `120 - 60 = 60` and the pool holds `60`.
4. `getTotalAssetTVL()` = pool `60` + counter `40` + unstaking `0` = **`100`**, but the protocol's real holdings are pool `60` + strategy `60` = **`120`**.

The reported TVL trails real holdings by the full `20` of un-credited yield, so `elyAsset` is deflated. A user who observes the un-accounted yield can mint `elyAsset` at the deflated price, wait for the operator to deallocate (realizing the yield into TVL and spiking the price), then redeem for a risk-free profit that belongs to existing holders. The same static-mirror flaw runs the other way for realized losses and slashing — the counter cannot be reduced without a withdrawal, so TVL and `elyAsset` stay over-inflated, allowing withdrawals of more than the protocol truly owns.

## Attack path

```mermaid
flowchart TD
  S0["TVL sums the three balances"]
  S1["Vault funds the strategy"]
  S2["Static tracker records allocation"]
  S3["Operator deallocates part of it"]
  S4["Tracker drops accrued yield"]
  H["Reported TVL trails real holdings — elyAsset mispriced"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L125** — TVL sums the three balances: getTotalAssetTVL adds the pool balance, the static strategy tracker, and the unstaking balance into the number that prices elyAsset.
2. **L132** — Vault funds the strategy: Setup: during allocation the vault transfers the principal into the restaking strategy, which now holds the real tokens.
3. **L135** — Static tracker records allocation: Setup: assetsAllocatedToStrategies is bumped by the allocated amount, recording 100 as the strategy's tracked holdings.
4. **L140** — Operator deallocates part of it: The operator withdraws part of the position from the strategy, pulling 60 tokens back into the vault's pool balance.
5. **L144** — Tracker drops accrued yield: Root cause: the tracker is decremented only by tokens withdrawn and never reconciled to the strategy's real balance, so in-strategy yield is silently lost.
6. **L150** — Unstaking balance is read: The unstaking-vault component of TVL is queried; with no pending unstakes it contributes nothing to the reported total.
7. **L152** — Unstaking resolves to zero: It returns zero, so reported TVL now rests entirely on the pool balance plus the stale, understated strategy tracker.
8. **L158** — Un-credited yield marks the gap: Reported TVL (100) trails real holdings (120) by the full 20 of un-credited yield, mispricing elyAsset; the gap is marked at the sink.

## Fix

**Value strategy holdings at their live balance in getTotalAssetTVL.** `getTotalAssetTVL` now
sums `IElytraStrategy(strategy).balanceOf(asset)` over every strategy the asset was allocated
to, instead of reading the static `assetsAllocatedToStrategies` mirror. The PoC's vault keeps
no list of strategies, so `allocateToStrategy` records each strategy once in two mappings
appended after the tracker. The tracker itself, its slot and the external interface are
unchanged; it is still updated as principal bookkeeping, but TVL no longer depends on it.

```diff
     function getTotalAssetTVL(address asset) public view returns (uint256 totalTVL) {
         uint256 poolBalance = IERC20(asset).balanceOf(address(this));
-        uint256 strategyAllocated = assetsAllocatedToStrategies[asset];
+        uint256 strategyAllocated = _getStrategiesBalance(asset); // FIX: live strategy balances (yield, P&L, slashing), not the static tracker
         uint256 unstakingVaultBalance = _getUnstakingVaultBalance(asset);
 
         return poolBalance + strategyAllocated + unstakingVaultBalance;
@@
     function allocateToStrategy(address asset, address strategy, uint256 amount) external {
         IERC20(asset).transfer(strategy, amount);
         IElytraStrategy(strategy).deposit(asset, amount);
-
+        _trackStrategy(asset, strategy); // FIX: remember the strategy so TVL can read its live balance
         // Called during allocation
         assetsAllocatedToStrategies[asset] += amount;
     }
@@
         uint256 withdrawn = IElytraStrategy(strategy).withdraw(asset, amount);
         if (withdrawn <= assetsAllocatedToStrategies[asset]) {
-            assetsAllocatedToStrategies[asset] -= withdrawn; // @> VULN: tracker decremented by tokens withdrawn, never reconciled to the strategy's real balance, so in-strategy yield/P&L is silently dropped from getTotalAssetTVL
+            assetsAllocatedToStrategies[asset] -= withdrawn; // principal bookkeeping only: getTotalAssetTVL no longer reads this tracker
         } else {
             assetsAllocatedToStrategies[asset] = 0;
         }
@@
+
+    // FIX (state appended after the tracker): the strategies each asset was allocated
+    // to, so getTotalAssetTVL reads what they really hold instead of a static mirror.
+    mapping(address => address[]) internal assetStrategies;
+    mapping(address => mapping(address => bool)) internal isAssetStrategy;
+
+    function _trackStrategy(address asset, address strategy) internal {
+        if (!isAssetStrategy[asset][strategy]) {
+            isAssetStrategy[asset][strategy] = true;
+            assetStrategies[asset].push(strategy);
+        }
+    }
+
+    function _getStrategiesBalance(address asset) internal view returns (uint256 total) {
+        address[] storage strategies = assetStrategies[asset];
+        for (uint256 i = 0; i < strategies.length; i++) {
+            total += IElytraStrategy(strategies[i]).balanceOf(asset);
+        }
+    }
```

**Why it stops the exploit.** The gap comes from `getTotalAssetTVL` adding the tracker (40 USDC
after the 60 USDC deallocation) instead of what the strategy really holds (60 USDC, the 20 of
yield included). With the fix the view reads the strategy's balance, so the same run reports
pool 60 + strategy 60 = 120 USDC, which is exactly what the protocol holds. The run's check that
TVL came back as the short 100 fails with `unexpected reported TVL`, the run is rolled back, and
no TVL gap is marked at the sink (0 `TVL-GAP`). Yield is also visible before any deallocation
(120 right after the +20), and a loss inside a strategy lowers TVL without a withdrawal, which
covers the finding's slashing case too.

**Provenance.** This is Option A of the Pashov Audit Group recommendation for H-04 (replace the
static tracker in `getTotalAssetTVL` with a live `IElytraStrategy(strategy).balanceOf(asset)`
view; [report](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md)).
The report marks the finding Resolved at fixes-review commit `0722d6f` of
`ElytraProtocol/contracts`, but that repository is private, so the shipped code could not be
checked. Recording the strategies per asset is ours: the PoC's vault has no strategy registry to
iterate. Options B (profit/loss reconciliation on deallocation) and C (a manual admin loss report)
are not needed once TVL reads live balances.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat.sol](patch/src/test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat.sol);
[test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat_patch.sol](test/63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_strategyTvlTrackingDrift` (control, original code) | PASS: tracker 40 vs strategy 60; reported TVL 100 vs real holdings 120, gap 20 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `unexpected reported TVL`, sink holds 0; replayed steps report 100 → 120 → 120, equal to real holdings |
| `test_patched_tvlTracksStrategyBalances` (functionality) | PASS: two strategies (one funded twice) counted once each, TVL 300; +30 yield → 330; 40 slashed → 290; full deallocation returns 290 to the pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the line where `getTotalAssetTVL`
reads the strategies' live balance (60 USDC instead of the tracker's 40).

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 63547-h-04-strategy-allocation-tracking-errors-affect-tvl-calculat_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **allocate 100, accrue +20 yield, deallocate 60, and read `getTotalAssetTVL` = 100 against real holdings of 120 — a 20 TVL gap that mis-prices elyAsset**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
