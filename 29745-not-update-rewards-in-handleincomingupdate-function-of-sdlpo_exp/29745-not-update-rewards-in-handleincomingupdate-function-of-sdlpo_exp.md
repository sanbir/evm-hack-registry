# Stake.Link rewards — incoming bridge update makes rewards insolvent
<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo.md -->
<!-- date: 2023-12 -->
> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/dos/frozen-funds
## Key info
| Field | Value |
|---|---|
| Impact | Secondary-chain reward distribution reverts |
| Chain | Local synthetic |
## TL;DR
The controller's effective balance is increased before its already accrued rewards are checkpointed. It then claims old rewards on newly added stake, exceeding the funded reward pool.
## The vulnerable code
```solidity
effectiveBalances[CONTROLLER] += uint256(change); // @> VULN: effective balance changes without first settling controller rewards at the old rewardPerToken.
```
## Attack walkthrough
The PoC funds 1000 rewards at reward-per-token one, grows controller effective balance from 1000 to 2000, and catches the resulting 2000-unit withdrawal revert.
## Diagrams
```mermaid
flowchart LR
    U[Incoming update] --> B[Controller balance doubles]
    B --> C[Old reward checkpoint remains]
    C --> D[Claim exceeds reward pool]
```
## Remediation
Call the reward update/checkpoint routine for the controller before changing its effective balance.
## Fix

**Settle the controller's rewards before an incoming update changes its balance.**
`handleIncomingUpdate` now runs `updateRewards(CONTROLLER)` before it touches the effective
balance. This is the fix Stake.Link shipped
([stakedotlink/contracts commit dc86d4ae](https://github.com/stakedotlink/contracts/commit/dc86d4ae58024d844f875a23eba4a6d393c61b51)).
The real modifier calls `RewardsPool.updateReward`, which stores the accrued amount in
`userRewards` and moves `userRewardPerTokenPaid`; the PoC's model has no such ledger, so the patch
appends a `userRewards` mapping after the last state variable and counts it in
`withdrawControllerRewards`, as `RewardsPool.withdrawableRewards` does. The existing storage
slots and function signatures are unchanged; the only additions are the modifier and the
`userRewards` mapping with its public getter.

```diff
-contract SDLPoolPrimary { address public constant CONTROLLER=address(0xCAFE); mapping(address=>uint) public effectiveBalances; uint public totalEffectiveBalance; uint public rewardPerToken; uint public rewardPool; mapping(address=>uint) public paid;
+contract SDLPoolPrimary { address public constant CONTROLLER=address(0xCAFE); mapping(address=>uint) public effectiveBalances; uint public totalEffectiveBalance; uint public rewardPerToken; uint public rewardPool; mapping(address=>uint) public paid; mapping(address=>uint) public userRewards;
  function seed() external {effectiveBalances[CONTROLLER]=1000;totalEffectiveBalance=1500;rewardPerToken=1;rewardPool=1000;}
- function handleIncomingUpdate(uint256, int256 change) external { if(change>0){effectiveBalances[CONTROLLER]+=uint256(change); totalEffectiveBalance+=uint256(change);} } // @> VULN: effective balance changes without first settling controller rewards at the old rewardPerToken.
- function withdrawControllerRewards() external {uint due=effectiveBalances[CONTROLLER]*(rewardPerToken-paid[CONTROLLER]); require(rewardPool>=due,"insufficient reward pool");rewardPool-=due;paid[CONTROLLER]=rewardPerToken;}
+ modifier updateRewards(address a) {userRewards[a]+=effectiveBalances[a]*(rewardPerToken-paid[a]); paid[a]=rewardPerToken; _;} function handleIncomingUpdate(uint256, int256 change) external updateRewards(CONTROLLER) { if(change>0){effectiveBalances[CONTROLLER]+=uint256(change); totalEffectiveBalance+=uint256(change);} } // FIX: settle the controller's rewards at its old balance before the balance changes
+ function withdrawControllerRewards() external {uint due=effectiveBalances[CONTROLLER]*(rewardPerToken-paid[CONTROLLER])+userRewards[CONTROLLER]; require(rewardPool>=due,"insufficient reward pool");rewardPool-=due;paid[CONTROLLER]=rewardPerToken;userRewards[CONTROLLER]=0;}
 }
```

**Why it stops the exploit.** The harm needs the new 1000 of bridged weight to claim the reward
period that was funded for the old 1000. With the fix the update first books
`userRewards[CONTROLLER] = 1000 * (1 - 0) = 1000` and sets `paid[CONTROLLER] = 1`, then doubles
the balance. The distribution owes `2000 * (1 - 1) + 1000 = 1000`, the pool holds 1000, so it pays
out and the pool ends at 0 instead of reverting on a 2000 claim. The run's check that the
distribution got stuck (`require(stuck)`) then reverts with `distribution should be insolvent`
and the whole run is rolled back.

**Provenance.** The AuditVault finding recommends adding `updateRewards(ccipController)` to
`handleIncomingUpdate`; Stake.Link made exactly that change in commit dc86d4ae ("bug fixes and
improvements", February 2024), which also contains unrelated fixes that are not part of this
patch. The `userRewards` ledger is ours: it is the part of `RewardsPool` the model leaves out, and
without it the settled amount would have nowhere to go.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo.sol](patch/src/test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo.sol);
[test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo_patch.sol](test/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unsettledBalanceBricksRewards` (control, original code) | PASS: the 2000-unit controller claim reverts, the 1000 pool stays unpaid |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `distribution should be insolvent`; replayed, the update settles 1000, the controller is paid 1000 and the pool ends at 0 |
| `test_patched_rewardsAccrueOnBalanceInEffect` (functionality) | PASS: period 1 paid on the old 1000 weight, period 2 on the new 2000 (3000 total, exactly what was funded), a second withdrawal pays nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed pool. "Go to the fix" stops on `handleIncomingUpdate`, where the
controller's rewards are now settled before its balance changes.

## Sources
- [AuditVault finding #29745](https://github.com/Auditware/AuditVault/blob/main/findings/29745-not-update-rewards-in-handleincomingupdate-function-of-sdlpo.md)
- [Stake.Link SDLPoolPrimary](https://github.com/Cyfrin/2023-12-stake-link/blob/main/contracts/core/sdlPool/SDLPoolPrimary.sol)
