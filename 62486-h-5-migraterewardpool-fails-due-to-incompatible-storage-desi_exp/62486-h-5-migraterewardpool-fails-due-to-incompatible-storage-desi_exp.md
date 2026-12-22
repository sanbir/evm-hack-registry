# Notional: migrateRewardPool is ineffective due to an immutable reward pool

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/main/notional-v4/src/rewards/AbstractRewardManager.sol#L44-L65 -->

## Root cause

migrateRewardPool updates the reward pool in storage only, but new LP deposits route through the strategy's immutable pool, so after migration 100e18 of fresh deposits still land in the deprecated old pool - the migration is silently ineffective.

```solidity
    IRewardPool public immutable rewardPool; // @> VULN (this line)
```

## Why it's exploitable here

migrateRewardPool updates the reward pool in storage only, but new LP deposits route through the strategy's immutable pool, so after migration 100e18 of fresh deposits still land in the deprecated old pool - the migration is silently ineffective.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["migrateRewardPool updates the reward pool in storage only, b"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L71** — Step: Executes `function _withdrawFromPreviousRewardPool(RewardPoolStorage memory old) internal {`
2. **L79** — Step: Executes `uint256 public poolTokenBalance;`
3. **L83** — Step: Executes `function migrateRewardPool(address poolToken, RewardPoolStorage memory newRewardPool) external {`
4. **L88** — Step: Executes `if (oldRewardPool.rewardPool != address(0)) {`
5. **L95** — Step: Executes `_getRewardPoolSlot().lastClaimTimestamp = uint32(block.timestamp);`
6. **L96** — Vulnerable line: Executes `_getRewardPoolSlot().rewardPool = newRewardPool.rewardPool;`
7. **L106** — Step: Executes `address internal constant SINK = 0x000000000000000000000000000000000000D00d;`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Let migrateRewardPool move the strategy's deposit pool, not just the stored one.**
`CurveConvex2Token.rewardPool` becomes a storage variable instead of an `immutable`. The
strategy binds to its reward manager once, in `setStrategy`, and `migrateRewardPool` now also
calls `strategy.migrateRewardPool(newPool)`, which only that manager may call. The verbatim
storage writes of `migrateRewardPool` and the reward manager's storage layout are unchanged;
the strategy gains two storage slots (`rewardPool`, then `rewardManager`) and two functions.

```diff
 contract CurveConvex2Token {
-    IRewardPool public immutable rewardPool; // @> VULN: immutable — never follows a migrateRewardPool storage change
+    IRewardPool public rewardPool; // FIX: mutable, so a migration also moves future deposits
     constructor(IRewardPool _rewardPool) { rewardPool = _rewardPool; }
-    /// @notice Every LP deposit is staked into the IMMUTABLE pool.
+    /// @notice Every LP deposit is staked into the CURRENT pool.
     function depositLp(uint256 amount) external { rewardPool.stake(amount); }
+
+    // FIX: migration logic for the strategy, driven by its reward manager.
+    address public rewardManager;
+    function bindRewardManager() external {
+        require(rewardManager == address(0), "reward manager already bound");
+        rewardManager = msg.sender;
+    }
+    function migrateRewardPool(IRewardPool newRewardPool) external {
+        require(msg.sender == rewardManager, "only reward manager");
+        rewardPool = newRewardPool;
+    }
 }
@@
-    function setStrategy(CurveConvex2Token s) external { strategy = s; }
+    function setStrategy(CurveConvex2Token s) external { strategy = s; s.bindRewardManager(); } // FIX: the strategy follows this manager's migrations
@@
         _getRewardPoolSlot().lastClaimTimestamp = uint32(block.timestamp);
-        _getRewardPoolSlot().rewardPool = newRewardPool.rewardPool; // @> VULN: updates the reward pool in STORAGE only; new deposits route through the strategy's IMMUTABLE pool, so this migration has no effect on future deposits
+        _getRewardPoolSlot().rewardPool = newRewardPool.rewardPool; // storage write; the strategy's deposit pool is moved below
         _getRewardPoolSlot().forceClaimAfter = newRewardPool.forceClaimAfter;
+        // FIX: move the strategy's deposit pool in the same call, so new LP deposits follow the migration
+        if (address(strategy) != address(0)) strategy.migrateRewardPool(IRewardPool(newRewardPool.rewardPool));
     }
```

**Why it stops the exploit.** The harm needs the stored pool and the pool that `depositLp`
stakes into to diverge after a migration. With the fix both change in the same
`migrateRewardPool` call, so the fresh 100e18 LP deposit is staked in the new pool and the
deprecated pool's staked balance stays 0. The PoC's own check
`require(depositedToOldPool == NEW_DEPOSIT)` then reverts with
`deposit did not go to old pool`, and no misdirected LP is recorded.

**Provenance.** The finding recommends adding migration logic to `CurveConvex2Token` so its
reward pool can move; the patch applies that recommendation
([judging issue #485](https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/485)).
Notional acknowledged the issue and did not change the code: the sponsor's reply is that a
reward pool migration requires a contract upgrade, i.e. a new vault implementation with the new
pool as its immutable, followed by `migrateRewardPool` in the same upgrade call (the audited
repository's `tests/TestRewardManager.sol` does this). The model in this PoC has no upgradeable
strategy, so it uses the recommendation instead. The model also leaves out access control
(the real `migrateRewardPool` is `onlyUpgradeAdmin`); the new strategy hook is restricted to the
bound reward manager.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi.sol](patch/src/test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi.sol);
[test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi_patch.sol](test/62486-h-5-migraterewardpool-fails-due-to-incompatible-storage-desi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_migrateRewardPool_ineffective` (control, original code) | PASS: after the migration the 100e18 deposit lands in the old pool, the new pool gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `deposit did not go to old pool`; replayed directly, the new pool holds 100e18 and the old pool 0 |
| `test_patched_depositsFollowEachMigration` (functionality) | PASS: deposits go to the initial pool, then follow two migrations; staked LP is moved each time (40e18, then 55e18 in the latest pool) |
| `test_patched_onlyRewardManagerMovesStrategyPool` (functionality) | PASS: another caller cannot move the strategy's pool or re-bind its manager |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line where `migrateRewardPool`
moves the strategy's pool.
