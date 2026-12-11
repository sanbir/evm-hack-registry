# Xyro UpDown — a price from 9 minutes after the end pays the wrong side

> **Vulnerability classes:** `vuln/oracle/stale-price` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l.md -->
<!-- date: 2024-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Xyro UpDown |
| **Finding** | Zokyo, AuditVault 45673 |
| **Vulnerable code** | `finalizeGame` freshness `require` |
| **Harm** | Down is paid 200. The end-time report pays up 200 on the control. |
| **Chain** | local synthetic |

## TL;DR

Each game has an end time, and the pot should be settled on the Chainlink report from that time. `finalizeGame` accepts any report whose timestamp is within 10 minutes after the end. A report from 9 minutes later has price 900 instead of the end price 1100. The down side takes both 100 stakes. The same game settled on the end-time report pays the up side 200.

## The vulnerable code

```solidity
require(
    priceTimestamp - endTime <= 10 minutes || block.timestamp - priceTimestamp <= 10 minutes,
    "Old chainlink report"
);
```

The current `xyro-io/smart-contracts` tree checks `priceTimestamp - endTime <= 1 minutes` and drops the second clause. This reduction keeps the check the finding quotes.

## Root cause

The window is measured from `endTime`, not from an equality with `endTime`. Nine minutes of price movement is enough to cross the starting price, so the later report names the other winner.

## Preconditions

Both sides have staked 100. The starting price is 1000. The report at `endTime` is 1100. The report at `endTime + 9 minutes` is 900. The game master submits that later report. The first clause of the `require` is true, so the call does not revert.

## Attack walkthrough

1. Up and down each lock 100. `endTime` is this block.
2. `finalizeGame` is called with timestamp `endTime + 9 minutes`.
3. `priceTimestamp - endTime` is 9 minutes, which is inside the 10 minute window.
4. Price 900 is below 1000, so the contract transfers 200 to down. Up's balance stays 0.
5. The control contract accepts only `priceTimestamp == endTime`. Price 1100 pays up 200. Down receives nothing.

## Diagrams

```mermaid
flowchart TD
    A["Both sides stake 100"] --> B["Report 9 minutes after the end"]
    B --> C["VULN: window accepts the report"]
    C --> D["Price 900 pays down 200"]
    D --> E["End-time price 1100 pays up 200"]
```

## Impact

The up player, who won on the price at `endTime`, receives none of the 200 pot. The down player is paid 200. The control, which requires the end-time report, pays that 200 to up.

## Remediation

Require the report timestamp to be the game end, not any timestamp inside a 10 minute band around it.

## Fix

**Accept only a final report from at most 1 minute after endTime.** `finalizeGame` now requires
`priceTimestamp - endTime <= 1 minutes` and drops the `block.timestamp - priceTimestamp <= 10 minutes`
alternative. Nothing else changes: same state variables, same functions, same arguments. This is
the check Xyro ships in `contracts/UpDown.sol` on main
([commit b6cdf10](https://github.com/xyro-io/smart-contracts/commit/b6cdf101d9)).

```diff
         if (windowed) {
-            // @> VULN: a report up to 10 minutes after endTime is accepted
+            // FIX: only a report from endTime to 1 minute after it is accepted (Xyro's fix)
             require(
-                priceTimestamp - endTime <= 10 minutes || block.timestamp - priceTimestamp <= 10 minutes,
+                priceTimestamp - endTime <= 1 minutes,
                 "Old chainlink report"
             );
```

**Why it stops the exploit.** The attack settles the game on the report from `endTime + 9 minutes`
(price 900, below the 1000 start). With the fix, `priceTimestamp - endTime` is 540 seconds, above the
60 second limit, and there is no second clause to let it through, so `finalizeGame` reverts with
`Old chainlink report`. The revert rolls back the whole run: down is paid nothing, up is paid
nothing, and the 400 tokens stay with the players' account. Removing the second clause also closes
the other path: a report taken long after the end but less than 10 minutes before the
finalize call is no longer accepted.

**Provenance.** Zokyo recommended evaluating the price at the exact end time. Xyro first cut both
windows from 10 minutes to 1 minute
([commit b19109f](https://github.com/xyro-io/smart-contracts/commit/b19109fc83), August 2024), then
removed the `block.timestamp` clause
([commit b6cdf10](https://github.com/xyro-io/smart-contracts/commit/b6cdf101d9), November 2024,
"finalize game only on endTime"). The patch applies the resulting check. It keeps the protocol's
1 minute tolerance rather than exact equality: a report up to 60 seconds after `endTime` is still
accepted, as on main.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l.sol](patch/src/test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l.sol);
[test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l_patch.sol](test/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: down paid 200 on the late report; the end-time control pays up 200 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Old chainlink report`; down and up get 0, no stake locked, the 400 tokens stay with the players |
| `test_patched_endTimeReportPaysTrueWinner` (functionality) | PASS: the end-time report (1100) pays up 200 |
| `test_patched_lateFinalizeWithEndTimeReport` (functionality) | PASS: finalized two hours late with the end-time report, up is still paid 200 |
| `test_patched_recentReportLongAfterEndRejected` | PASS: a report 30 s old but two hours after the end reverts; the pot stays locked |
| `test_patched_reportPastOneMinuteRejected` | PASS: a report from `endTime + 61 s` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed game. "Go to the fix" stops on the freshness `require` that now
rejects the 9 minute late report.

## How to reproduce

```bash
cd 45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45673-final-prices-within-a-threshold-of-10-minutes-are-accepted-l.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
- Game contract, fixed on main: https://github.com/xyro-io/smart-contracts/blob/main/contracts/UpDown.sol
