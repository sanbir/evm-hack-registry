# FuroStream — a top-up is paid to the recipient and then withdrawn again

> **Vulnerability classes:** `vuln/logic/incorrect-state-transition` · `vuln/logic/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime.md -->
<!-- date: 2022-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Sushi FuroStream |
| **Finding** | Sigma Prime, AuditVault 19585 |
| **Vulnerable code** | `updateStream` deposits to `recipient` |
| **Harm** | The recipient withdraws 400 of another depositor's escrow. The control leaves that escrow at 1000. |
| **Chain** | local synthetic |

## TL;DR

`updateStream` sends the top-up tokens to the stream recipient and still adds the returned shares to the stream. The recipient already has the tokens. `withdraw` then pays those shares out of the contract, which is holding another depositor's balance. A 400 top-up moves 400 from that escrow to the recipient. Depositing the top-up to the stream contract, which is the fix, returns only the sender's own 400 and leaves the other 1000 in place.

## The vulnerable code

```solidity
depositedShares = _depositToken(
    stream.token,
    stream.sender,
    recipient, // should be address(this)
    topUpAmount,
    fromBentoBox
);
```

The deployed fix passes `address(this)`.

## Root cause

The deposit destination and the share accounting disagree. Shares are an obligation of the contract, but the tokens were delivered to the recipient.

## Preconditions

The stream contract already holds 1000 from another depositor. The caller is the stream recipient and tops up by 400. The top-up transfer is from the caller to the caller, so it does not increase their balance. The following withdraw does.

## Attack walkthrough

1. `updateStream(400)` calls `_depositToken` with the recipient.
2. The function still increases `depositedShares` by 400.
3. `withdraw` transfers 400 from the contract to the recipient.
4. The recipient's balance rises by 400. The contract is left holding 600 of the original 1000.
5. The control deposits the 400 into the contract and withdraws it back. The caller's balance is unchanged by that pair, and the other depositor's 1000 is intact.

## Diagrams

```mermaid
flowchart TD
    A["Contract holds 1000 for someone else"] --> B["VULN: top-up is paid to the recipient"]
    B --> C["Shares still increase by 400"]
    C --> D["Withdraw takes 400 from the escrow"]
    D --> E["Control escrow stays at 1000"]
```

## Impact

The other depositor's escrow falls from 1000 to 600. The recipient gains 400 that the top-up never added to the contract. The control path does not touch that 1000.

## Remediation

Pass `address(this)` as the deposit recipient so the top-up tokens and the credited shares stay in the same place.

## Fix

**Deposit the stream top-up to the contract.** `updateStream` passes `address(this)` to `_depositToken`. The credited `depositedShares` are then an obligation of the contract that holds the tokens. Storage layout and the external interface are unchanged. The `payRecipient = false` branch already deposited to the contract and is left as written. This is the change Sushi shipped in [furo PR 14](https://github.com/sushiswap/furo/pull/14) ([0282cc2](https://github.com/sushiswap/furo/commit/0282cc2be08c)) and kept in [PR 16](https://github.com/sushiswap/furo/pull/16).

```diff
     function updateStream(uint256 topUpAmount) external returns (uint256 deposited) {
         address to = payRecipient ? recipient : address(this);
         if (payRecipient) {
-            // @> VULN: top-up shares are credited while the tokens are paid to the recipient
-            deposited = _depositToken(msg.sender, recipient, topUpAmount);
+            // FIX: top-up shares are credited only after the tokens are deposited here
+            deposited = _depositToken(msg.sender, address(this), topUpAmount);
         } else {
             deposited = _depositToken(msg.sender, to, topUpAmount);
         }
```

**Why it stops the exploit.** The stream already holds 1000e18 from another depositor. The caller tops up by 400e18. Those tokens land in the contract, `depositedShares` becomes 400e18, and `withdraw` pays that 400e18 back, leaving the contract holding 1000e18. The run requires that balance to be 600e18, so `require(victimLeft == 600 ether)` reverts with `victim escrow was not raided`. The whole run rolls back: the stream holds 1000e18, the caller still has 800e18, and `stolen` stays 0. The same top-up and withdraw, without that check, returns 400e18 and leaves the 1000e18 escrow.

**Provenance.** Sigma Prime SSAF-02. The recommendation is to pass `address(this)` as the `_depositToken` recipient in `updateStream`. Sushi commit [0282cc2](https://github.com/sushiswap/furo/commit/0282cc2be08c) in [PR 14](https://github.com/sushiswap/furo/pull/14) does that (`fixed the direct deposit to recipient instead of the contract`). The report's resolution points at [PR 16](https://github.com/sushiswap/furo/pull/16). Its `ssaf-02` commit [f2b2c903](https://github.com/sushiswap/furo/commit/f2b2c9039629) adds a trailing space after `address(this)`. PR 16 also rewrites `updateStream` for SSAF-06 and makes it `payable` (SSAF-10). This synthetic models the deposit destination, so the patch takes the one-argument change. The `payRecipient = false` branch stays as the control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime.sol](patch/src/test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime.sol);
[test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime_patch.sol](test/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: stolen 400e18, victim escrow 600e18, control escrow 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `victim escrow was not raided`; escrow stays 1000e18; the same top-up and withdraw return 400e18 and leave 1000e18 |
| `test_patched_topUpIsHeldUntilWithdraw` (functionality) | PASS: a different sender pays 400e18 into the contract; the recipient balance stays 0 until withdraw pays them 400e18 and leaves the other 1000e18. The `payRecipient = false` branch does the same with a second 400e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed stream. "Go to the fix" stops on `_depositToken(msg.sender, address(this), topUpAmount)`.

## How to reproduce

```bash
cd 19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19585-stream-updates-are-paid-directly-to-the-recipient-sigmaprime.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/sushi/auction-maker-furo/review.pdf
- Fixed `updateStream` deposits to `address(this)`: https://etherscan.io/address/0x4ab2fc6e258a0ca7175d05ff10c5cf798a672cae#code
