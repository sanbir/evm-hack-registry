# Suzaku: `disabledTime >= timestamp` counts a boundary-disabled operator as active, diluting real operators

> **Vulnerability classes:** vuln/boundary-condition · vuln/reward-dilution · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61235-timestamp-boundary-condition-causes-reward-dilution-for-acti.md -->

## Root cause

_wasActiveAt returns active when `disabledTime >= timestamp`, so an operator disabled at exactly the epoch start is still counted as active. Its stake inflates the epoch's total stake ~2x, diluting the genuinely-active operator's reward share to 50 ETH instead of the full 100 ETH — the lost 50 ETH stays stuck.

```solidity
    // VERBATIM vulnerable boundary check from the finding
    function _wasActiveAt(uint48 enabledTime, uint48 disabledTime, uint48 timestamp) private pure returns (bool) {
        return enabledTime != 0 && enabledTime <= timestamp && (disabledTime == 0 || disabledTime >= timestamp); // @> `>=` counts an operator disabled exactly at `timestamp` as still active
    }
```

## Why it's exploitable here

- `>=` treats the disable timestamp as still-active at the exact boundary, an off-by-one on the epoch edge.
- The boundary-disabled operator's stake is added to the epoch's total stake.
- The genuinely-active operator's pro-rata share is halved by the inflated denominator, and the lost rewards stay stuck.

## Attack path

```mermaid
flowchart TD
  A["Operator disabled exactly at epoch start"] --> B["_wasActiveAt uses disabledTime >= timestamp"]
  B --> C["Boundary-disabled operator counted as active"]
  C --> D["totalStake inflated ~2x"]
  D --> E["Active operator diluted: 100 ETH → 50 ETH"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `AvalancheL1Middleware`:

1. **Line 63** — **VULN.** the active check uses disabledTime >= timestamp, so an operator disabled exactly at the epoch start passes as active.
2. **Line 80** — _wasActiveAt returns true, so the disabled-at-boundary operator is included rather than skipped.
3. **Line 85** — totalStake += the extra operator's stake, roughly doubling the total and halving the honest operator's reward share.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 61235-timestamp-boundary-condition-causes-reward-dilution-for-ac_exp
forge test -vv
```

Expected: both tests PASS — the exploit test disables an operator at the epoch boundary and asserts the active operator is diluted to 50 ETH; the fixed strict comparison restores the full 100 ETH. The browser EVM Playground is served at `/hacks/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac/`.

## Remediation

Use a strict `disabledTime > timestamp` so an operator disabled at the boundary is excluded from that epoch.

## Fix

**Treat an operator disabled at the epoch timestamp as inactive.** `_wasActiveAt` now requires `disabledTime > timestamp`. Storage layout and the external interface stay the same. `AvalancheL1MiddlewareFixed` in the PoC file is unchanged.

This is the comparison Suzaku shipped ([commit 9bbbcfc](https://github.com/suzaku-network/suzaku-core/pull/155/commits/9bbbcfce7bedd1dd4e60fdf55bb5f13ba8ab4847)). The same commit also changes `MiddlewareVaultManager._wasActiveAt`; this PoC models only `AvalancheL1Middleware._wasActiveAt`.

```diff
     function _wasActiveAt(uint48 enabledTime, uint48 disabledTime, uint48 timestamp) private pure returns (bool) {
-        return enabledTime != 0 && enabledTime <= timestamp && (disabledTime == 0 || disabledTime >= timestamp); // @> `>=` counts an operator disabled exactly at `timestamp` as still active
+        return enabledTime != 0 && enabledTime <= timestamp && (disabledTime == 0 || disabledTime > timestamp); // FIX: disabled at `timestamp` is not active
     }
```

**Why it stops the exploit.** Alice is registered with `disabledTime` equal to the epoch start 1000. On the patched check that timestamp is no longer active, so `calcAndCacheStakes` skips her 100 ETH stake. `totalStake` is 100 ETH, Charlie's reward stays 100 ETH, and the marker mints 0 to the sink. On the original code the same run counted Alice, inflated `totalStake` to 200 ETH, and left Charlie with 50 ETH.

**Provenance.** Cyfrin recommended excluding operators disabled at the exact timestamp. Suzaku shipped that change in commit 9bbbcfc (`disabledTime > timestamp` in both `_wasActiveAt` copies). The patch applies the shipped comparison to this PoC's `AvalancheL1Middleware`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac.sol](patch/src/test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac.sol); [test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac_patch.sol](test/61235-timestamp-boundary-condition-causes-reward-dilution-for-ac_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_boundaryRewardDilution` (control, original code) | PASS: `totalStake` 200 ETH; Charlie's reward 50 ETH; marker records 50 ETH diluted |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `totalStake` 100 ETH; Charlie's reward 100 ETH; marker records 0 |
| `test_patched_activeOperatorsStillCached` (honest operators) | PASS: still-active, later-disabled, and enabled-at-start operators are cached; boundary-disabled, earlier-disabled, and never-enabled operators are excluded |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed middleware. "Go to the fix" stops on `_wasActiveAt` for Alice, where `disabledTime > timestamp` now returns false.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61235-timestamp-boundary-condition-causes-reward-dilution-for-acti.md
