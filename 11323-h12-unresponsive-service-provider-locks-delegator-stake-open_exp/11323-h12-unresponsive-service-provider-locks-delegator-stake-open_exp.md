# Audius unresponsive provider locks 1000 of delegator stake

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/11323-h12-unresponsive-service-provider-locks-delegator-stake-open.md -->
<!-- date: 2020-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Audius |
| **Finding** | OpenZeppelin H12, AuditVault 11323 |
| **Vulnerable code** | `DelegateManager.undelegateStake` |
| **Harm** | 1000 AUDIO cannot be withdrawn |
| **Chain** | local synthetic |

## TL;DR

`undelegateStake` reverts while `claimPending` is true for the service provider. `claimPending` stays true once a round is funded and the provider has not claimed, and only the provider can call `claimRewards`. After the undelegate lockup (block 50, replayed at block 100) the delegator still cannot exit. 1000 AUDIO remains in the manager. Writing the provider's last-claim block forward, which is what letting anyone claim does, makes the same `undelegateStake` return the 1000.

## The vulnerable code

```solidity
require(undelegateRequests[delegator].lockupExpiryBlock <= block.number, "Lockup must be expired");
// @> VULN: an unresponsive SP never claims, so _claimPending stays true and this require reverts
require(!_claimPending(undelegateRequests[delegator].serviceProvider), "Undelegate not permitted for SP pending claim");
```

```solidity
function claimPending(address _sp) external view returns (bool pending) {
    uint256 lastClaimedForSP = staking.lastClaimedFor(_sp);
    (,,, uint256 numEndpoints,,) = spFactory.getServiceProviderDetails(_sp);
    return (lastClaimedForSP < fundBlock && numEndpoints > 0);
}
```

## Root cause

The exit is gated on a claim that only the service provider is allowed to submit. If that account never calls `claimRewards`, `lastClaimedFor` stays behind `fundBlock` and every delegator of that provider is stuck.

## Preconditions

The provider has at least one endpoint, a funding round exists (`fundBlock = 1`), and `lastClaimedFor` is 0. The delegator's lockup expiry is block 50. The replay uses a single block, number 100, which is already past that expiry. No timestamp warp is required.

## Attack walkthrough

1. The delegator deposits 1000 AUDIO. The request expires at block 50 and names the provider.
2. `undelegateStake` sees `50 <= 100`, so the lockup is over.
3. `claimPending` is true.
4. The require reverts. The 1000 stays in the manager and the delegator balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Delegator deposits 1000"] --> B["Lockup block 50 is already behind block 100"]
    B --> C["Provider never calls claimRewards"]
    C --> D["claimPending stays true"]
    D --> E["VULN: undelegateStake reverts"]
    E --> F["1000 AUDIO cannot be withdrawn"]
```

## Impact

1000 AUDIO is locked. The delegator cannot withdraw it while the provider is unresponsive. The control sets `lastClaimedFor` to the funded round and `undelegateStake` returns the 1000 to the delegator.

## Remediation

Let any account call `claimRewards` for a service provider, so a missed claim cannot freeze delegator exits.

## Fix

**Let anyone process a provider's claim, and settle a pending claim on undelegate.**
`claimRewardsFor(sp)` no longer reverts with `only service provider`: any caller can process the
provider's claim, which in this model records the current block as its last claim. In
`undelegateStake` the pending-claim `require` becomes a call that processes the claim first, so the
exit goes on. The storage layout is unchanged and `claimRewardsFor` keeps its selector (`external`
becomes `public` so `undelegateStake` can call it). The changed lines are replaced in place, so no
other line moves.

```diff
         require(undelegateRequests[delegator].lockupExpiryBlock <= block.number, "Lockup must be expired");
-        // @> VULN: an unresponsive SP never claims, so _claimPending stays true and this require reverts
-        require(!_claimPending(undelegateRequests[delegator].serviceProvider), "Undelegate not permitted for SP pending claim");
+        // FIX: anyone may now claim for the SP, so the exit settles a pending claim instead of reverting
+        if (_claimPending(undelegateRequests[delegator].serviceProvider)) claimRewardsFor(undelegateRequests[delegator].serviceProvider);
         unstakeAmount = undelegateRequests[delegator].amount;
         token.transferFrom(address(this), delegator, unstakeAmount);
     }
 
-    function claimRewardsFor(address sp) external {
-        // absent on the vulnerable manager — only the SP could move the round forward
-        sp;
-        revert("only service provider");
+    function claimRewardsFor(address sp) public {
+        // FIX: callable by anyone for any SP (Audius PR #556: claimRewards(address _serviceProvider)).
+        // Processing the claim records this block as the SP's last claim, so claimPending turns false.
+        claimsManager.staking().updateClaimHistory(sp, block.number);
     }
```

**Why it stops the exploit.** The stake was locked because only the provider could clear its
pending claim. In the patched run, `undelegateStake` at block 100 finds the claim pending
(`lastClaimedFor` 0 is behind `fundBlock` 1) and processes it through `claimRewardsFor`. That
records block 100 as the provider's last claim and the transfer returns the 1000 AUDIO to the
delegator. The undelegate call now succeeds, so the run's `require(!ok, "undelegate should revert")`
fails and the run is rolled back. Replaying the same mint, `delegate` and `undelegateStake` calls
without the run's checks pays the delegator 1000 AUDIO and leaves the manager with 0.

**Provenance.** OpenZeppelin recommended letting anyone call `claimRewards` with a service-provider
argument. Audius shipped that in
[pull request #556](https://github.com/AudiusProject/audius-protocol/pull/556): `claimRewards()`
became `claimRewards(address _serviceProvider)`, with every `msg.sender` replaced by
`_serviceProvider` and no caller check. The patch makes this PoC's `claimRewardsFor(sp)` the same
permissionless claim. Audius kept the pending-claim `require` in `undelegateStake`, so a delegator
of an unresponsive provider first calls `claimRewards(sp)` and then `undelegateStake`. The PoC's run
calls only `undelegateStake`, so the patch also has the exit process the pending claim itself. That
part is our addition. It keeps the order the `require` protected: the claim is processed before the
stake leaves.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open.sol](patch/src/test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open.sol);
[test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open_patch.sol](test/11323-h12-unresponsive-service-provider-locks-delegator-stake-open_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_undelegate_reverts_and_locks_1000` (control, original code) | PASS: `undelegateStake` reverts on the pending claim; the manager holds 1000 AUDIO, the delegator 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `undelegate should revert`; the same `delegate` + `undelegateStake` returns 1000 AUDIO to the delegator, the manager holds 0 and the claim is recorded at block 100 |
| `test_patched_anyoneClaimsForProviderAndChecksStillHold` (functionality) | PASS: undelegate still reverts with no request and before the lockup expiry; a stranger's `claimRewardsFor` at block 90 clears the pending claim and pays the stranger nothing; the exit at block 100 pays 1000 and does not process a second claim |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops in `claimRewardsFor`, where the
delegator's exit records the provider's claim.

## How to reproduce

```bash
cd 11323-h12-unresponsive-service-provider-locks-delegator-stake-open_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/11323-h12-unresponsive-service-provider-locks-delegator-stake-open.md
- OpenZeppelin: https://blog.openzeppelin.com/audius-contracts-audit/
- `undelegateStake`: https://github.com/AudiusProject/audius-protocol/blob/6f3b31562b9d4c43cef91af0a011986a2580fba2/eth-contracts/contracts/DelegateManager.sol#L252
- `claimPending`: https://github.com/AudiusProject/audius-protocol/blob/6f3b31562b9d4c43cef91af0a011986a2580fba2/eth-contracts/contracts/ClaimsManager.sol#L312
