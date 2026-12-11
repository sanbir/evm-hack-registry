# Royco: the first protocol-fee claim bills the campaign end timestamp

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/fee-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Treasury is paid 1,700.0864 tokens. The one-day fee is 0.0864. Depositors fund the extra 1,700 |
| **Vulnerable contract** | `ERC4626i.claimProtocolFees` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | First claim uses a zero last-claimed timestamp as the start of the fee window |

## TL;DR

`claimProtocolFees` sets `elapsed` to `campaign.end - feeRewardsLastClaimed`. On the first claim that stored value is 0, so elapsed is the absolute end timestamp. A campaign from 1,700,000,000 to 1,700,086,400 at 1e12 tokens per second owes 0.0864 tokens. The first claim pays 1,700.0864 and empties the depositors. Using `start` when the stored timestamp is 0 pays 0.0864 and leaves 1,700 tokens in the vault.

## Background

Cantina's August 2024 Royco review, reported by Kurt Barry. The sponsor acknowledged the finding and said `ERC4626i` was being rewritten rather than patched. The fee is `elapsed * protocolFeeRate`. The missing floor is the campaign start.

## The vulnerable code

```solidity
CampaignData storage _campaignData = campaignIdToData[campaignId];
uint256 lastUpdated = feeRewardsLastClaimed[campaignId];
// @> VULN: lastUpdated is 0 on the first claim, so elapsed is campaign.end instead of end minus start
uint256 elapsed = (_campaignData.end - lastUpdated);
uint256 owed = (elapsed * _campaignData.protocolFeeRate);
```

The recommended change, from the report, is to assign `lastUpdated = campaignData.start` when `feeRewardsLastClaimed` is 0.

## Root cause

`feeRewardsLastClaimed` is unset until the first claim writes it. Subtracting 0 from `end` counts every second from the unix epoch through the campaign end, not the seconds the campaign was actually live.

## Preconditions

- Campaign start is 1,700,000,000 and end is 86,400 seconds later.
- `protocolFeeRate` is 1e12 tokens per second.
- Depositors have funded the vault with the 1,700.0864 tokens the buggy formula will bill.
- No earlier claim has stored a timestamp for this campaign id.

## Attack walkthrough

1. The campaign is configured. The fair window is 86,400 seconds.
2. The vault is funded with 1,700.0864 tokens.
3. The first `claimProtocolFees` reads last-claimed as 0.
4. Elapsed becomes 1,700,086,400. The bill is that number times 1e12.
5. The treasury receives 1,700.0864. The vault is empty.
6. The excess over 0.0864 is 1,700 tokens. The control pays 0.0864 and leaves 1,700 with depositors.

## Diagrams

```mermaid
flowchart TD
    A["Campaign runs 86400 seconds at 1e12 tokens per second"] --> B["First claim reads feeRewardsLastClaimed as 0"]
    B --> C["VULN sets elapsed to the end timestamp 1700086400"]
    C --> D["Treasury is paid 1700.0864 tokens"]
    D --> E["Depositors lose the extra 1700 tokens"]
    B --> F["Control uses campaign start when the stored time is 0"]
    F --> G["Control pays 0.0864 and leaves 1700 in the vault"]
```

## Impact

The protocol treasury receives 1,700.0864 campaign tokens on a fee that should have been 0.0864 tokens. The 1,700 token gap is taken from depositors, and the vault balance is 0. The control claim pays 0.0864 and leaves those 1,700 tokens in the vault.

## Remediation

When `feeRewardsLastClaimed[campaignId]` is 0, set `lastUpdated` to `campaignData.start` before computing elapsed.

## Fix

**Start the first protocol-fee claim at the campaign start.** When `feeRewardsLastClaimed` is
still 0, `claimProtocolFees` now sets `lastUpdated` to `_campaignData.start` before computing
`elapsed`. That is the only change: the line replaces the comment above the `elapsed` calculation,
so line numbers, the storage layout and the interface are as before. Later claims, where a
timestamp has been recorded, are computed exactly as before.

```diff
     function claimProtocolFees(uint256 campaignId) external {
         CampaignData storage _campaignData = campaignIdToData[campaignId];
         uint256 lastUpdated = feeRewardsLastClaimed[campaignId];
-        // @> VULN: lastUpdated is 0 on the first claim, so elapsed is campaign.end instead of end minus start
+        if (lastUpdated == 0) lastUpdated = _campaignData.start; // FIX: the first claim starts at the campaign start
         uint256 elapsed = (_campaignData.end - lastUpdated);
         uint256 owed = (elapsed * _campaignData.protocolFeeRate);
         elapsedSeen = elapsed;
```

**Why it stops the exploit.** The harm is the first claim's `elapsed`: `end - 0` = 1,700,086,400
seconds, billing 1,700.0864 tokens. With the fix `elapsed` is `end - start` = 86,400 seconds and
the claim pays 0.0864 tokens. The run's check that it saw the buggy elapsed
(`require(vault.elapsedSeen() == END)`) reverts with `elapsed`, the whole run is rolled back and
the treasury holds 0. Building the same state on the patched vault and claiming pays the treasury
0.0864 tokens and leaves 1,700 tokens with the depositors.

**Provenance.** Cantina's recommendation (Kurt Barry, [Royco review, August 2024](https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf)):
when `feeRewardsLastClaimed[campaignId] == 0`, assign `lastUpdated` to `_campaignData.start`.
Royco acknowledged the finding and did not patch `ERC4626i` because the contract was being
rewritten, so there is no protocol fix commit; the patch applies the recommendation as written.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f.sol](patch/src/test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f.sol);
[test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f_patch.sol](test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_first_claim_bills_1700_extra` (control, original code) | PASS: billed 1,700.0864 tokens, fair fee 0.0864, vault left with 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `elapsed`; treasury holds 0. The same state claimed on the patched vault pays 0.0864 and leaves 1,700 tokens in the vault |
| `test_patched_laterClaimsBillOnlyNewTime` (functionality) | PASS: first claim pays one day (0.0864), a repeat claim pays 0, extending the campaign by a day bills only that day (0.1728 in total) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the line that replaces the zero
timestamp with the campaign start.

## How to reproduce

```bash
cd 46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f_exp
forge test -vv
```

`test_exploit_first_claim_bills_1700_extra` asserts a 1,700.0864 bill, a 0.0864 fair fee, and an empty vault. `test_control_first_claim_uses_campaign_start` asserts a 0.0864 payment and 1,700 tokens left for depositors. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f.md
- Cantina Royco report, August 2024: https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf
