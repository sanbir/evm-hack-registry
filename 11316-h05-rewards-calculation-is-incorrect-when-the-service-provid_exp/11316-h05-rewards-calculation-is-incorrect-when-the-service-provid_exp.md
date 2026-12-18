# Audius `claimRewards` pays the delegator 550 instead of 50

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid.md -->
<!-- date: 2020-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Audius |
| **Finding** | OpenZeppelin H05, AuditVault 11316 |
| **Vulnerable code** | `DelegateManager.claimRewards` |
| **Harm** | Delegator is paid 550 AUDIO; the fair share of the minted rewards is 50 |
| **Chain** | local synthetic |

## TL;DR

The service provider has 1000 locked in a pending decrease, 1000 unlocked, and 1000 delegated. `processClaim` mints 100. `totalRewards` is computed as staking balance minus outside balance: `3100 - 2000 = 1100`, which is the locked 1000 plus the minted 100. The delegator is credited `1000 * 1100 / 2000 = 550`. Using the minted 100, the same formula pays 50. The control sets `totalRewards` to the minted amount and pays 50.

## The vulnerable code

```solidity
_processClaim();
uint256 _totalBalanceInStaking = token.balanceOf(address(this));
uint256 _totalBalanceInSPFactory = UNLOCKED.add(spLockedStake);
_totalBalanceInSPFactory = _totalBalanceInSPFactory.sub(spLockedStake);
uint256 _totalBalanceOutsideStaking = _totalBalanceInSPFactory.add(DELEGATED);
// ...
uint256 _totalRewards = totalBalanceInStaking.sub(totalBalanceOutsideStaking);
// @> VULN: totalRewards is locked stake plus minted rewards, not the minted rewards alone
totalRewards = _totalRewards;
```

`_totalRewards` is the audited subtraction. viaIR maps the store on the next line, which is what the playground highlights.

## Root cause

The pending decrease is subtracted from the service-provider factory balance and therefore from the "outside" total, but it is still inside the staking balance. Subtracting outside from staking adds the locked stake back in and calls it rewards.

## Preconditions

A decrease-stake request of 1000 is pending. Delegated stake is 1000, unlocked service-provider stake is 1000, and the round mints 100 of rewards. The delegator is paid from that inflated total.

## Attack walkthrough

1. `processClaim` mints 100. Staking balance is 3100.
2. Outside balance is unlocked 1000 plus delegated 1000 = 2000. The locked 1000 was subtracted.
3. `totalRewards` is stored as 1100.
4. Delegator credit is `1000 * 1100 / 2000 = 550`. Fair credit is 50.
5. 550 AUDIO is transferred to the delegator.

## Diagrams

```mermaid
flowchart TD
    A["Pending decrease of 1000"] --> B["processClaim mints 100"]
    B --> C["VULN: totalRewards = 3100 - 2000 = 1100"]
    C --> D["Delegator credit is 550"]
    D --> E["Fair credit is 50"]
    E --> F["Delegator is paid 550"]
```

## Impact

The delegator is paid 550 AUDIO against a fair 50. `totalRewards` is 1100 against 100 minted. The extra 450 is principal. The control pays 50.

Audius later reported a second skew in the service-provider base that can cancel the aggregate recorded stake. This reduction isolates the `totalRewards` formula the report blames and shows the delegator payment that formula produces.

## Remediation

Set `totalRewards` to the amount `processClaim` minted, and do not reconstruct it from the difference of two balances that treat locked stake differently.

## Fix

**Use the rewards processClaim minted as totalRewards.** `_processClaim()` now returns the
amount it minted, `_validateClaimRewards()` passes it back as a fourth return value, and
`claimRewards()` sets `totalRewards` to it instead of `totalBalanceInStaking - totalBalanceOutsideStaking`.
Nothing else changes: the storage layout, the external interface and the share formulas are as
before. This is the fix Audius shipped in
[audius-protocol PR #562](https://github.com/AudiusProject/audius-protocol/pull/562).

```diff
-    function _processClaim() internal {
+    function _processClaim() internal returns (uint256 mintedRewards) {
         token.mint(address(this), FAIR_REWARDS);
+        return FAIR_REWARDS; // FIX: processClaim returns the rewards it minted
     }
 
     function _validateClaimRewards()
         internal
-        returns (uint256 totalBalanceInStaking, uint256 totalBalanceInSPFactory, uint256 totalBalanceOutsideStaking)
+        returns (uint256 totalBalanceInStaking, uint256 totalBalanceInSPFactory, uint256 totalBalanceOutsideStaking, uint256 mintedRewards)
     {
         uint256 spLockedStake = LOCKED;
-        _processClaim();
+        uint256 _mintedRewards = _processClaim();
         uint256 _totalBalanceInStaking = token.balanceOf(address(this));
         uint256 _totalBalanceInSPFactory = UNLOCKED.add(spLockedStake);
         _totalBalanceInSPFactory = _totalBalanceInSPFactory.sub(spLockedStake);
         uint256 _totalBalanceOutsideStaking = _totalBalanceInSPFactory.add(DELEGATED);
-        return (_totalBalanceInStaking, _totalBalanceInSPFactory, _totalBalanceOutsideStaking);
+        return (_totalBalanceInStaking, _totalBalanceInSPFactory, _totalBalanceOutsideStaking, _mintedRewards);
     }
 
     function claimRewards() external {
         (
             uint256 totalBalanceInStaking,
             uint256 totalBalanceInSPFactory,
-            uint256 totalBalanceOutsideStaking
+            uint256 totalBalanceOutsideStaking,
+            uint256 mintedRewards
         ) = _validateClaimRewards();
-        // @> VULN: totalRewards is locked stake plus minted rewards, not the minted rewards alone
-        uint256 _totalRewards = totalBalanceInStaking.sub(totalBalanceOutsideStaking);
+        // FIX: totalRewards is the amount processClaim minted, not staking minus outside balance
+        uint256 _totalRewards = mintedRewards;
         totalRewards = _totalRewards;
```

**Why it stops the exploit.** The harm comes from `totalRewards = 3100 - 2000 = 1100`: the
pending 1000 decrease is inside the staking balance but was subtracted from the outside balance,
so it comes back as "rewards". With the fix `totalRewards` is the 100 that was minted, the
delegator is credited `1000 * 100 / 2000 = 50` (equal to the fair credit) and 50 AUDIO is
transferred. The run's check that the basis was the inflated 1100 (`require(mgr.totalRewards() == 1100 ether, ...)`)
reverts with `paid basis 1100`, the whole run is rolled back, and the delegator holds 0 while the
manager keeps its 3000. Making the same claim directly on the patched manager pays the delegator
50 and leaves 3050 in the manager.

**Provenance.** OpenZeppelin's H05 recommends that `processClaim` return the minted rewards and
that `totalRewards` be set to that return value. Audius did this in PR #562 (merge commit
`3a47277`): `ClaimsManager.processClaim` returns `mintedRewards` and
`DelegateManager._validateClaimRewards` returns it as `totalRewards`. The patch adopts that core
change. The same PR also stopped subtracting the locked stake from the service-provider factory
balance, moved that subtraction into `totalActiveFunds` and the service-provider share base, and
added a `require(mintedRewards == totalBalanceInStaking.sub(totalBalanceOutsideStaking), "Reward amount mismatch")`
sanity check. In this reduction the locked stake is already subtracted once from the active-funds
base, so the shares come out the same (delegator 50, service provider 50 of the 100 minted); those
restructurings are left out to keep the diff to the root cause.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid.sol](patch/src/test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid.sol);
[test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid_patch.sol](test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_550_instead_of_50` (control, original code) | PASS: `totalRewards` 1100, delegator paid 550 against a fair 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `paid basis 1100`; delegator holds 0, manager keeps 3000; the same claim made directly records `totalRewards` 100 and pays 50 |
| `test_patched_claimsPayOnlyMintedRewards` (functionality) | PASS: two claim rounds each record `totalRewards` 100 and pay 50; the manager ends with 3100, the 3000 principal intact |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops where `totalRewards` is stored as the
100 that was minted.

## How to reproduce

```bash
cd 11316-h05-rewards-calculation-is-incorrect-when-the-service-provid_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid.md
- OpenZeppelin: https://blog.openzeppelin.com/audius-contracts-audit/
- `claimRewards`: https://github.com/AudiusProject/audius-protocol/blob/6f3b31562b9d4c43cef91af0a011986a2580fba2/eth-contracts/contracts/DelegateManager.sol#L352
