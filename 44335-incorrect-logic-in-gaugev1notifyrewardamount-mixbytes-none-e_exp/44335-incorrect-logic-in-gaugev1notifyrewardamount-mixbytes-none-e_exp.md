# EYWA — notifyRewardAmount pays stakers 200 EYWA instead of 1,000

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | EYWA |
| **Finding** | MixBytes EYWA DAO audit, AuditVault 44335 |
| **Vulnerable code** | `GaugeV1.notifyRewardAmount` |
| **Harm** | Stakers receive 200 EYWA instead of the notified 1,000 |
| **Chain** | local synthetic |

## TL;DR

`notifyRewardAmount(amount_)` never pulls `amount_` from the escrow vote manager. It opens a Merkl campaign for `balanceOf(address(this))`. The gauge already holds 200 EYWA. The manager notifies 1,000 and only approves. Stakers receive 200. The 1,000 stays with the manager.

## The vulnerable code

```solidity
function notifyRewardAmount(uint256 amount_) external {
    if (msg.sender != s_escrowVoteManager) {
        revert UnauthorizedCaller();
    }
    IERC20 m_eywa = IERC20(s_eywa);
    uint256 m_balance = m_eywa.balanceOf(address(this));
    if (m_balance * 1 hours / EPOCH_DURATION >= DISTRIBUTION_CREATOR.rewardTokenMinAmounts(address(m_eywa))) {
        m_eywa.approve(address(DISTRIBUTION_CREATOR), m_balance);
        IDistributionCreator.CampaignParameters memory m_campaignParameters = s_campaignParameters;
        // @> VULN: campaign amount is the gauge balance, not amount_, and amount_ is never transferFrom'd
        m_campaignParameters.amount = m_balance;
        DISTRIBUTION_CREATOR.createCampaign(m_campaignParameters);
    }
}
```

`amount_` is unused. The manager's call approves the gauge and does not transfer. The gauge's existing 200 EYWA is above the creator's minimum (`200e18 * 1 hours / 1 weeks` is about 1.19e18, and the minimum is 1e18), so a campaign is created for 200.

The control `transferFrom`s `amount_` into the gauge and sets the campaign amount to `amount_`. Stakers then receive 1,000 EYWA. The pre-existing 200 stays in the gauge.

## Root cause

The campaign is sized off the gauge's token balance at the start of the call, and the function never moves `amount_` in. A gauge with a leftover balance campaigns that leftover. A gauge with a zero balance campaigns nothing, even when `amount_` is large. Either way the notified amount is not what stakers receive. Here the leftover is smaller than the notification, so stakers are underpaid.

## Preconditions

`msg.sender` is the escrow vote manager. The manager has approved the gauge for `amount_` and has not transferred it. The gauge's current EYWA balance, scaled by `1 hours / EPOCH_DURATION`, meets `rewardTokenMinAmounts`. Here that balance is 200 EYWA and `amount_` is 1,000 EYWA.

## Attack walkthrough

1. The gauge holds 200 EYWA. The manager holds 1,000 EYWA.
2. The manager approves the gauge for 1,000 and does not transfer. Its balance stays 1,000.
3. The manager calls `notifyRewardAmount(1000e18)`.
4. The gauge reads `balanceOf(this)` and gets 200. That balance passes the minimum, so the creator is approved for 200.
5. The campaign amount is set to 200. `createCampaign` pulls 200 EYWA from the gauge and pays the stakers.
6. Stakers hold 200 EYWA. The manager still holds the notified 1,000. Stakers were short 800 EYWA.

The control transfers the 1,000 into the gauge and campaigns `amount_`. Stakers receive 1,000 EYWA. The manager's balance ends at 0. The original 200 remains in the gauge, unspent by this campaign.

## Diagrams

```mermaid
flowchart TD
    A["Gauge already holds 200 EYWA"] --> B["Manager notifies 1000 EYWA and does not transfer it"]
    B --> C["Gauge reads balanceOf itself and gets 200"]
    C --> D["VULN: campaign amount is set to 200"]
    D --> E["createCampaign pays stakers 200 EYWA"]
    E --> F["Notified 1000 stays with the manager"]
    F --> G["Stakers received 200 instead of 1000"]
```

## Impact

Stakers receive 200 EYWA from this notification instead of 1,000. The 800 EYWA difference, and the full notified 1,000, never leaves the escrow vote manager. The gauge's leftover 200 is what gets distributed. A later notification repeats the same substitution whenever the gauge balance and `amount_` differ.

## Remediation

`transferFrom` `amount_` from the escrow vote manager into the gauge, then set `m_campaignParameters.amount` to `amount_` (the value that was just pulled), not to the balance from before that transfer.

## Fix

**Pull the notified amount into the gauge before sizing the campaign.** `notifyRewardAmount`
now `transferFrom`s `amount_` from the escrow vote manager before it reads its balance, so the
balance it campaigns includes the notified amount. That is the only behavioural change: the
storage layout, the interface and the rest of the function are as before.

```diff
         IERC20 m_eywa = IERC20(s_eywa);
+        m_eywa.transferFrom(msg.sender, address(this), amount_); // FIX: pull the notified amount_ in first
         uint256 m_balance = m_eywa.balanceOf(address(this));
         if (m_balance * 1 hours / EPOCH_DURATION >= DISTRIBUTION_CREATOR.rewardTokenMinAmounts(address(m_eywa))) {
             m_eywa.approve(address(DISTRIBUTION_CREATOR), m_balance);
             IDistributionCreator.CampaignParameters memory m_campaignParameters = s_campaignParameters;
-            // @> VULN: campaign amount is the gauge balance, not amount_, and amount_ is never transferFrom'd
-            m_campaignParameters.amount = m_balance;
+            m_campaignParameters.amount = m_balance; // FIX: the balance now includes amount_
             m_campaignParameters.startTimestamp = uint32(block.timestamp);
             m_campaignParameters.duration = uint32(EPOCH_DURATION);
             DISTRIBUTION_CREATOR.createCampaign(m_campaignParameters);
```

**Why it stops the exploit.** The harm is that the manager's approval is never spent, so the
notified 1,000 EYWA stays with the manager and the campaign is the gauge's stale 200. With the
fix the 1,000 moves into the gauge first, the balance read is 1,200, and `createCampaign` pays
the stakers 1,200 (the notified 1,000 plus the 200 leftover). The run's check that the
campaign used the stale 200 (`require(campaignAmount == GAUGE_BALANCE)`) reverts with
`campaign used 200` and the run is rolled back. Sending the same notification from the
manager afterwards leaves the manager with 0 and the stakers with 1,200.

**Provenance.** MixBytes marks the finding fixed in eywa-dao commit `39fba4b`, which is on
EYWA's private GitLab. EYWA's
[GaugeV1 documentation](https://docs.eywa.fi/developer-documentation/guide-for-developers/technical-documentation-for-eywa-dao-smart-contracts/gaugev1)
describes the shipped function: transfer `amount_` from the caller, check the new balance
against the minimum, approve the whole balance and set the campaign amount to the new balance.
The patch follows that. Two differences: the fixed contract uses SafeERC20's
`safeTransferFrom`, while the PoC's reduction has no SafeERC20 and calls its token's
`transferFrom` (which reverts on a short balance or allowance); and the shipped fix campaigns
the whole balance rather than exactly `amount_` as the Remediation above suggests, so a
leftover below the creator's minimum rolls into the next campaign instead of sitting in the
gauge.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e.sol](patch/src/test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e.sol);
[test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e_patch.sol](test/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stakers_receive_200_instead_of_1000` (control, original code) | PASS: campaign 200, stakers receive 200, the notified 1,000 stays with the manager |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `campaign used 200`; then the same notification from the manager campaigns 1,200, stakers receive 1,200, the manager ends at 0 |
| `test_patched_notifyPullsAndCampaignsAmount` (functionality) | PASS: on an empty gauge, notifying 1,000 pulls 1,000 and campaigns 1,000 |
| `test_patched_belowMinimumCarriesOver` (functionality) | PASS: a 100 notification below the minimum is held; the next 100 campaigns 200; a non-manager caller reverts with `UnauthorizedCaller` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the `transferFrom` that now pulls the
notified 1,000 into the gauge.

## How to reproduce

```bash
cd 44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44335-incorrect-logic-in-gaugev1notifyrewardamount-mixbytes-none-e.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#1-incorrect-logic-in-gaugev1notifyrewardamount
- Audited commit: https://gitlab.ubertech.dev/blockchainlaboratory/eywa-dao/blob/29465033f28c8d3f09cbc6722e08e44f443bd3b2/contracts/GaugeV1.sol#L54-69
- Audit window: 14 Nov 2024 to 13 Jan 2025, report dated 15 Jan 2025
