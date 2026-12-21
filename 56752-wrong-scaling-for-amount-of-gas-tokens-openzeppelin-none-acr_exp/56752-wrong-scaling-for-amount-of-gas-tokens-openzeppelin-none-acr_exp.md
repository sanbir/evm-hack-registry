# Across withdraws an 18-decimal gas fee in the custom token's own decimals

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/dos/gas-limit

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The funder is charged 2e16 raw units. The 6-decimal fee is 20000 raw units. The inbox receives 1e12 times the owed fee |
| **Vulnerable contract** | `Arbitrum_CustomGasToken_Adapter._pullCustomGas` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the relayer) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `getL1CallValue` is 18-decimal and is withdrawn unscaled |

## TL;DR

OpenZeppelin's Across diff audit says `getL1CallValue` returns `L2_MAX_SUBMISSION_COST + L2_GAS_PRICE * l2GasLimit`, and both terms are 18-decimal. `_pullCustomGas` withdraws that amount from `CUSTOM_GAS_TOKEN_FUNDER` and the inbox pulls it. `L2_GAS_PRICE` is 5 gwei. `relayMessage` uses a 2_000_000 gas limit. With a 0.01e18 submission cost the sum is 2e16. For a 6-decimal gas token the owed amount is `2e16 / 1e12 = 20000` raw units, 0.02 token. The withdraw moves 2e16 raw units, which is 20_000_000_000 tokens. The ratio is 1e12. The control divides before the withdraw and moves 20000 units, leaving the funder with `2e16 - 20000`.

## Background

`Arbitrum_CustomGasToken_Adapter` pays Arbitrum retryable tickets in the orbit chain's custom gas token. `AbsInbox` wants `maxSubmissionCost` and `maxFeePerGas` at 18 decimals. The token amount passed to `createRetryableTicket` is denominated in the token's own decimals. The adapter at commit `f56146a0` (2024-08-28) uses the 18-decimal sum as that token amount. The report's example is USDC, 6 decimals, which is short of 18 by `10^12`.

## The vulnerable code

```solidity
l2GasLimit = RELAY_MESSAGE_L2_GAS_LIMIT;
submissionCost = L2_MAX_SUBMISSION_COST;
gasTerm = L2_GAS_PRICE * l2GasLimit;
requiredL1CallValue = submissionCost + gasTerm;
fair = requiredL1CallValue / SCALE;
// @> VULN: 18-decimal getL1CallValue is withdrawn in the token's own decimals
balanceOf[FUNDER] -= requiredL1CallValue;
balanceOf[INBOX] += requiredL1CallValue;
```

`L2_GAS_PRICE` is `5e9`. `RELAY_MESSAGE_L2_GAS_LIMIT` is `2_000_000`. `SCALE` is `1e12`.

## Root cause

`getL1CallValue` is correct as an 18-decimal fee and wrong as a token amount whenever the custom gas token does not have 18 decimals. The withdraw and the inbox pull both consume it unchanged.

## Preconditions

- Submission cost is 1e16. Gas price is 5 gwei. The message gas limit is 2_000_000.
- The custom gas token has 6 decimals, so the scale factor is 1e12.
- The funder holds 2e16 raw units, exactly the unscaled fee, so the oversized withdraw succeeds.

## Attack walkthrough

1. `relayMessage` sets `l2GasLimit` to 2_000_000.
2. The submission term is 1e16. The gas term is `5e9 * 2_000_000 = 1e16`.
3. `getL1CallValue` is 2e16.
4. The 6-decimal amount is 20000 raw units.
5. The funder balance is reduced by 2e16. The inbox balance increases by 2e16.
6. `2e16 / 20000` is 1e12. The funder is empty.
7. The control withdraws 20000 and the funder keeps `2e16 - 20000`.

## Diagrams

```mermaid
flowchart TD
    A["Submission cost 1e16 plus 5 gwei times 2000000 gas"] --> B["getL1CallValue is 2e16 at 18 decimals"]
    B --> C["6-decimal fee is 2e16 divided by 1e12 which is 20000"]
    B --> D["VULN withdraws 2e16 token units from the funder"]
    D --> E["Inbox receives 2e16 units"]
    C --> F["Control withdraws 20000 units"]
    E --> G["Charged amount is 1e12 times the owed fee"]
    F --> G
```

## Impact

The gas-token funder pays 2e16 raw units into the inbox. The fee owed in a 6-decimal token is 20000 raw units, 0.02 token. The charge is larger by `10^12`. At 6 decimals, 2e16 units is 20_000_000_000 tokens. The control moves 20000 units and does not empty the funder.

## Remediation

Scale `getL1CallValue` by `10^(18 - tokenDecimals)` before `CUSTOM_GAS_TOKEN_FUNDER.withdraw` and before the `tokenTotalFeeAmount` passed to `createRetryableTicket`. For a 6-decimal token the divisor is `1e12`.

## Fix

**Scale the 18-decimal call value to the custom gas token's decimals.** The funder debit, the inbox credit, and `pulled` now use `ceil(requiredL1CallValue / SCALE)` instead of the raw 18-decimal fee. For this 6-decimal token `SCALE` is `1e12`, so a `2e16` call value withdraws `20000` units. `requiredL1CallValue` stays the 18-decimal sum. Storage layout and the external interface are unchanged. This is the conversion Across shipped ([PR #589](https://github.com/across-protocol/contracts/pull/589)): `getL1CallValue` returns `_from18ToNativeDecimals(...)`, which ceil-divides when native decimals are below 18.

```diff
         fair = requiredL1CallValue / SCALE;
-        // @> VULN: 18-decimal getL1CallValue is withdrawn in the token's own decimals
-        balanceOf[FUNDER] -= requiredL1CallValue;
-        balanceOf[INBOX] += requiredL1CallValue;
-        pulled = requiredL1CallValue;
+        // FIX: scale the 18-decimal call value to the 6-decimal token (ceil, as Across PR #589)
+        balanceOf[FUNDER] -= (requiredL1CallValue + SCALE - 1) / SCALE;
+        balanceOf[INBOX] += (requiredL1CallValue + SCALE - 1) / SCALE;
+        pulled = (requiredL1CallValue + SCALE - 1) / SCALE;
```

**Why it stops the exploit.** `getL1CallValue` is still `1e16 + 5e9 * 2_000_000 = 2e16`. The patched withdraw ceil-divides that by `1e12`, so the funder is charged `20000` units and the inbox receives `20000`. The run still requires `pulled == 2e16`, so it reverts with `pulled` and the transfer is rolled back: the funder keeps `2e16` and the inbox holds `0`. An honest relay of the same fee withdraws `20000` and leaves the funder with `2e16 - 20000`.

**Provenance.** OpenZeppelin recommended scaling the amount returned by `getL1CallValue` by the custom token's decimals, then using that scaled value for the funder withdraw and for `tokenTotalFeeAmount`. Across shipped that in [PR #589](https://github.com/across-protocol/contracts/pull/589) (merge `bf55da02`): `getL1CallValue` now returns `_from18ToNativeDecimals` of the 18-decimal sum, with ceil when native decimals are below 18. This model hardcodes a 6-decimal token and `SCALE = 1e12`, and it records the 18-decimal sum as `requiredL1CallValue`, so the patch applies the same ceil conversion at the three places that treat that sum as a token amount. `GasScaled` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr.sol](patch/src/test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr.sol); [test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr_patch.sol](test/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraws_unscaled_fee` (control, original code) | PASS: funder charged 2e16, inbox 2e16, fair 20000, ratio 1e12 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `pulled`; funder keeps 2e16, inbox 0 |
| `test_patched_scaledFeeLeavesFunderRemainder` (functionality) | PASS: honest scaled withdraw moves 20000 and leaves the funder with `2e16 - 20000` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed adapter. "Go to the fix" stops on the funder debit that now withdraws 20000 units.

## How to reproduce

```bash
cd 56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr_exp
forge test -vv
```

`test_exploit_withdraws_unscaled_fee` asserts a 2e16 pull, a fair amount of 20000, a ratio of 1e12, an empty funder, and an inbox balance of 2e16. `test_control_scales_before_withdraw` asserts a 20000 pull and a funder remainder of `2e16 - 20000`. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56752-wrong-scaling-for-amount-of-gas-tokens-openzeppelin-none-acr.md
- Vulnerable adapter: https://github.com/across-protocol/contracts/blob/f56146a01ca9c62e6206a2c23c55dbe01a25a912/contracts/chain-adapters/Arbitrum_CustomGasToken_Adapter.sol
- OpenZeppelin write-up: https://blog.openzeppelin.com/across-protocol-diff-audit
