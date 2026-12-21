# InfraVault — permissionless reward claim strands tokens on the MetaVault

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55624-infravaults-permissionless-reward-claiming-can-allow-anyone.md -->
<!-- date: 2025-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Dolomite POLVaults (InfraredBGTMetaVault) |
| **Finding** | Cyfrin / 0kage, AuditVault 55624 |
| **Vulnerable code** | `MultiRewards.getRewardForUser` and `InfraredBGTMetaVault._performDepositRewardByRewardType` |
| **Harm** | 1000 reward tokens stuck on the MetaVault. The owner's claim forwards 0. |
| **Chain** | local synthetic |

## TL;DR

Infrared's `getRewardForUser(user)` is public. It transfers that user's accrued rewards to `user` and zeros the accounting entry. A stranger calls it with the MetaVault as `user`. The 1000 tokens arrive on the MetaVault, but `_performDepositRewardByRewardType` only forwards the amount the claim was told, which is now 0. The tokens sit on the vault. The owner's balance stays 0. Adding `token.balanceOf(address(this))` to the forwarded amount lets the owner claim the same 1000.

## The vulnerable code

```solidity
function getRewardForUser(address _user) public {
    uint256 reward = rewards[_user];
    if (reward > 0) {
        // @> VULN: any caller pays `_user` and then clears the claimable balance.
        token.transfer(_user, reward);
        rewards[_user] = 0;
    }
}

function _performDepositRewardByRewardType(uint256 _amount) internal returns (uint256) {
    if (_amount == 0) {
        return 0;
    }
    token.transfer(owner, _amount);
}
```

The audited Infrared function is the `MultiRewards` loop quoted in the report: it low-level-calls `transfer` to `_user` with a 200,000 gas stipend and, on success, sets `rewards[_user][token] = 0`. There is no `msg.sender == _user` check. This reduction is one reward token and a normal `transfer`; the permissionless pay-and-zero is the same.

The MetaVault only runs `_performDepositRewardByRewardType` on its own claim, and it passes the earned amount captured before that call. After a stranger has already claimed, earned is 0, so the function returns without moving the balance that just arrived.

## Root cause

Two pieces have to line up. Infrared lets anyone trigger a user's payout. The MetaVault assumes rewards only arrive inside its own claim, and it forwards the accounted amount rather than the tokens it is holding. A payout that lands between those two steps is invisible to the forwarder.

## Preconditions

The MetaVault has a non-zero Infrared reward balance. No role and no approval are required to call `getRewardForUser`. One transaction is enough.

## Attack walkthrough

1. Infrared holds 1000 reward tokens credited to the MetaVault. `earned(meta)` is 1000.
2. A stranger calls `getRewardForUser(meta)`.
3. Infrared transfers 1000 to the MetaVault and sets `rewards[meta]` to 0.
4. The owner calls `claim`. It reads earned 0, calls `getRewardForUser` again (nothing left), and `_performDepositRewardByRewardType(0)` returns 0.
5. The MetaVault still holds 1000. The owner holds 0. `forwarded` is 0.

The control uses the report's fix: `_amount += token.balanceOf(address(this))` before the forward. The same stranger call still pushes 1000 onto the vault, and the owner's `claim` then sends those 1000 to the owner. The vault balance ends at 0.

## Diagrams

```mermaid
flowchart TD
    A["MetaVault has 1000 claimable rewards"] --> B["Stranger calls getRewardForUser"]
    B --> C["VULN: 1000 paid to the MetaVault, accounting set to 0"]
    C --> D["Owner claim reads earned = 0"]
    D --> E["Forwarder returns without transferring"]
    E --> F["1000 stuck on the MetaVault, owner received 0"]
```

## Impact

The vault owner cannot use the 1000 reward tokens. They are not burned and not sent to the attacker; they are locked in the MetaVault because no claim path looks at the raw balance. The report notes the production vault is upgradeable, so the lock is recoverable by an upgrade, but until then the owner cannot deploy those rewards in Dolomite. This run shows the 1000 unclaimable.

## Remediation

In `_performDepositRewardByRewardType`, add the vault's current token balance to the amount being deposited or forwarded, as in the Dolomite fix. That makes tokens pushed by a third-party `getRewardForUser` claimable by the owner.

## Fix

**Forward the MetaVault's reward-token balance after claiming.** `claim()` now calls `getRewardForUser` first, then forwards `token.balanceOf(address(this))` instead of the pre-claim `earned` amount. Storage layout and the external interface are unchanged. This is the fix Dolomite shipped ([commit d0a638a](https://github.com/dolomite-exchange/dolomite-margin-modules/commit/d0a638aefdda72925329b2da60f405cd4450f78a)): after claiming, `_getReward` deposits or forwards `IERC20.balanceOf(address(this))` rather than the amount captured before the claim.

```diff
     function claim() external returns (uint256 paid) {
-        uint256 amount = infra.earned(address(this));
         infra.getRewardForUser(address(this));
+        uint256 amount = token.balanceOf(address(this));
         paid = _performDepositRewardByRewardType(amount);
     }
```

**Why it stops the exploit.** A stranger can still call `getRewardForUser(meta)` and push 1000 tokens onto the MetaVault while clearing `rewards[meta]`. The owner's `claim` then reads a vault balance of 1000 and `_performDepositRewardByRewardType` transfers those 1000 to the owner. The exploit's `require(stuck == N)` fails with `rewards not stuck in the metavault`; the vault holds 0 and the owner holds 1000.

**Provenance.** Protocol fix in [dolomite-margin-modules d0a638a](https://github.com/dolomite-exchange/dolomite-margin-modules/commit/d0a638aefdda72925329b2da60f405cd4450f78a). Cyfrin's recommended sample `_amount += token.balanceOf(address(this))` would double-count a normal claim in this reduction, because `claim` captured `earned` before `getRewardForUser` paid the vault. The patch uses the shipped balance-after-claim amount instead.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone.sol](patch/src/test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone.sol); [test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone_patch.sol](test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_locks_rewards_in_the_metavault` (control, original code) | PASS: 1000 stuck on the MetaVault, owner received 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `rewards not stuck in the metavault`; owner holds 1000, vault holds 0 |
| `test_patched_ownerCanClaimAccruedRewards` (honest claim) | PASS: owner claims 1000 with no stranger call; vault empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed MetaVault. "Go to the fix" stops on `claim()` reading `token.balanceOf(address(this))`.

## How to reproduce

```bash
cd 55624-infravaults-permissionless-reward-claiming-can-allow-anyone_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55624-infravaults-permissionless-reward-claiming-can-allow-anyone.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-04-24-cyfrin-dolomite-POLVaults-v2.0.md
- Dolomite fix: https://github.com/dolomite-exchange/dolomite-margin-modules/commit/d0a638aefdda72925329b2da60f405cd4450f78a
- Infrared vault the report cites: https://berascan.com/address/0x67b4e6721ad3a99b7ff3679caee971b07fd85cd1
