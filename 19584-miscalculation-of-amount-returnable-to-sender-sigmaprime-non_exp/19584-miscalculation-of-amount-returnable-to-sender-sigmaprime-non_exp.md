# Sushi Furo — cancelStream pays the sender 400 shares that already left

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-state-transition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Sushi Furo streams |
| **Finding** | Sigma Prime, AuditVault 19584 |
| **Vulnerable code** | `FuroStream.cancelStream` sender balance |
| **Harm** | Sender is paid 900 instead of 500. The extra 400 is another depositor's shares |
| **Chain** | local synthetic |

## TL;DR

Halfway through a 1000-share stream, 500 shares have streamed and 400 were already withdrawn. `recipientBalance` is `500 - 400 = 100`. `senderBalance` is `1000 - 100 = 900`, because the withdrawn shares were subtracted twice, once inside the recipient balance and again by not adding them back only to the sender. The fair sender amount is 500. The extra 400 empties the contract, which also held another depositor's 400. The control subtracts the streamed amount and pays the sender 500, leaving 400 behind.

## The vulnerable code

```solidity
recipientBalance = ((depositedShares * timeDelta) / duration) - withdrawnShares;
// @> VULN: recipientBalance already subtracted withdrawnShares, so the sender is paid those shares again
uint256 senderBalance = depositedShares - recipientBalance;
```

The control uses `senderBalance = depositedShares - streamed`.

## Root cause

`recipientBalance` is the amount still payable, not the amount streamed. Subtracting it from the deposit returns the unstreamed shares plus everything already withdrawn. The contract does not hold those withdrawn shares anymore, so the overpayment is taken from other balances in the same contract.

## Preconditions

The stream started at timestamp 0 and ends at twice the current timestamp, so it is exactly halfway. Deposited shares are 1000e18, withdrawn shares are 400e18. The contract holds 1000e18, of which 400e18 belong to another depositor. No warp is used.

## Attack walkthrough

1. Open the stream and fund the contract with 1000e18.
2. `cancelStream` computes recipient 100e18 and sender 900e18.
3. Both are paid. The contract balance is 0.
4. The sender forwards the 400e18 overpayment. The other depositor's book is still 400e18 and the tokens are gone.

## Diagrams

```mermaid
flowchart TD
    A["1000 deposited, 400 already withdrawn, halfway streamed"] --> B["recipientBalance is 100"]
    B --> C["VULN: senderBalance is 1000 minus 100"]
    C --> D["Sender is paid 900 instead of 500"]
    D --> E["The extra 400 empties the other depositor"]
```

## Impact

The sender receives 400e18 that had already been withdrawn. That 400e18 is the other depositor's balance. The control pays the sender 500e18 and the recipient 100e18 and leaves 400e18 in the contract.

## Remediation

Set `senderBalance` to `depositedShares - streamed`, where `streamed` does not subtract `withdrawnShares`. Sigma Prime records the fix in PR 16.

## Fix

**Pay the sender only the shares that have not streamed.** `cancelStream` computes the shares streamed so far, then sets `senderBalance` to `depositedShares - streamed` and `recipientBalance` to `streamed - withdrawnShares`. Storage layout and the external interface are unchanged. `FuroStreamFixed` is left as the control. This is the accounting Sushi shipped in [furo PR 14](https://github.com/sushiswap/furo/pull/14) and kept in [PR 16](https://github.com/sushiswap/furo/pull/16).

```diff
     function cancelStream() external {
         Stream memory s = stream;
         uint256 timeDelta = block.timestamp - s.startTime;
-        uint256 recipientBalance =
-            ((s.depositedShares * timeDelta) / (s.endTime - s.startTime)) - uint256(s.withdrawnShares);
-        // @> VULN: recipientBalance already subtracted withdrawnShares, so the sender is paid those shares again
-        uint256 senderBalance = uint256(s.depositedShares) - recipientBalance;
+        uint256 streamed = (s.depositedShares * timeDelta) / (s.endTime - s.startTime);
+        uint256 recipientBalance = streamed - uint256(s.withdrawnShares);
+        // FIX: sender keeps only the shares that have not streamed
+        uint256 senderBalance = uint256(s.depositedShares) - streamed;
         token.transfer(s.sender, senderBalance);
         token.transfer(s.recipient, recipientBalance);
```

**Why it stops the exploit.** Halfway through, 500e18 have streamed and 400e18 were already withdrawn. The patched cancel pays the sender 500e18 and the recipient 100e18. The run still requires the sender balance to be 900e18, so `require(got == 900 ether)` reverts with `sender paid 900` and the whole run rolls back: the sink holds 0 and `senderBalancePaid` stays 0. Completing the same cancel without that check leaves 400e18 in the stream contract. The sink stays empty.

**Provenance.** Sigma Prime SSAF-01. The recommendation is `senderBalance = depositedShares - (depositedShares * timeDelta / duration)`. Sushi's [PR 14](https://github.com/sushiswap/furo/commit/82a2fec559f4e873d0d7cc7261cb59bacb8e17b4) does that by computing `streamed` first and using it for both balances. The report's resolution points at [PR 16](https://github.com/sushiswap/furo/commit/e2f2d24fb0f4d310fe7066e116dac6f8c6c090f5), whose `ssaf-01` commit keeps the same formula, renames `bal` to `streamed`, and narrows those locals to `uint64`/`uint128`. This synthetic stores `uint256` fields, so the patch takes the accounting and not the casts.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non.sol](patch/src/test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non.sol);
[test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non_patch.sol](test/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sender_takes_400_already_withdrawn` (control, original code) | PASS: sender paid 900e18, sink receives 400e18, stream balance 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `sender paid 900`; sink 0; the same cancel pays the sender 500e18 and the recipient 100e18 and leaves 400e18 |
| `test_patched_cancelPaysUnstreamedShares` (functionality) | PASS: no withdrawal pays 500e18/500e18 and empties the contract; one quarter streamed with 100e18 withdrawn pays the sender 750e18 and the recipient 150e18 and leaves 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed stream. "Go to the fix" stops on `senderBalance = depositedShares - streamed`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19584-miscalculation-of-amount-returnable-to-sender-sigmaprime-non.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/sushi/auction-maker-furo/review.pdf
- Audited commit: Sushi `a5d8d50`
