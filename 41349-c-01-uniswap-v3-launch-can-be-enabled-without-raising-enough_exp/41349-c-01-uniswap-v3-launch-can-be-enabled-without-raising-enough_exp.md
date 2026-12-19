# Groupcoin: Uniswap v3 launch is enabled 15 ETH short

> **Vulnerability classes:** `vuln/logic/missing-check` · `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The launch pulls 835 ETH after this token raised 820. 15 ETH is taken from the other token's reserve, which falls from 20 to 5 |
| **Vulnerable contract** | `GroupcoinFactory.enableUniswapV3Launch` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the buyer) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | The gate is `unitPrice >= thresholdPrice`, not ETH raised |

## TL;DR

The report's test buys 8,200,000 tokens while liquidity needs about 8,357,142. This reduction keeps that ratio: unit price crosses the threshold after 820 tokens, and the launch still takes ETH for 835. The missing 15 ETH is subtracted from another Groupcoin's 20 ETH reserve. The pool receives 835 ETH. Further buys of this token are closed, so the shortfall cannot be filled by its own sales.

## The vulnerable code

```solidity
uint256 unitPrice = getUnitPrice(tokenId);
require(unitPrice >= THRESHOLD_PRICE, "NotAtThreshold"); // @> VULN: unit price reaches the threshold before token1Amount of ETH has been raised
uint256 shortfall = need - have;
otherRaised -= shortfall;
```

```diff
- require(unitPrice >= THRESHOLD_PRICE, "NotAtThreshold");
+ require(sold[tokenId] >= TOKENS_FOR_LIQUIDITY, "not enough sold");
```

## Root cause

`thresholdPrice` is treated as a proxy for "enough ETH was paid." The unit price hits that level before `token1Amount` of ETH has been raised. The launch then spends a fixed ETH amount and, when this token is short, spends ETH that belongs to other tokens in the same factory.

## Preconditions

- Another token's reserve in the factory is 20 ETH.
- Buying 820 tokens of this token raises 820 ETH and sets unit price to 820, which equals the threshold.
- Liquidity requires 835 ETH. Buys are refused after the launch commits.

## Attack walkthrough

1. The other reserve is credited 20 ETH.
2. 820 tokens are bought. Raised ETH is 820.
3. `enableUniswapV3Launch` is called.
4. Unit price 820 meets the threshold. Sold amount is not checked against 835.
5. 15 ETH is taken from the other reserve. It falls to 5.
6. The pool holds 835 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Other Groupcoin reserve holds 20 ETH"] --> B["This token sells 820 and raises 820 ETH"]
    B --> C["enableUniswapV3Launch reads unit price"]
    C --> D["VULN threshold is met before 835 ETH exists"]
    D --> E["15 ETH is taken from the other reserve"]
    E --> F["Pool receives 835 ETH. Other reserve is 5"]
```

## Impact

The other token's buyers lose 15 ETH of backing. This token cannot sell the remaining tokens after the launch commits, so the factory is insolvent relative to the liquidity it promised both tokens. Gating the launch on tokens sold, not on unit price, keeps the launch inside the ETH this token actually raised.

## Fix

**Gate the Uniswap v3 launch on tokens sold.** `enableUniswapV3Launch` requires `sold[tokenId] >= TOKENS_FOR_LIQUIDITY` (835) instead of `unitPrice >= THRESHOLD_PRICE` (820). Storage layout and the external interface are unchanged: `getUnitPrice` still returns tokens sold, and `THRESHOLD_PRICE` is still 820. The shortfall math is unchanged. At 835 sold, raised ETH equals the 835 ETH the pool takes, so the shortfall is 0 and `otherRaised` is not touched.

```diff
     function enableUniswapV3Launch(uint256 tokenId) external {
-        uint256 unitPrice = getUnitPrice(tokenId);
-        require(unitPrice >= THRESHOLD_PRICE, "NotAtThreshold"); // @> VULN: unit price reaches the threshold before token1Amount of ETH has been raised
-        // FIX: require(sold[tokenId] >= TOKENS_FOR_LIQUIDITY, "not enough sold");
+        require(sold[tokenId] >= TOKENS_FOR_LIQUIDITY, "not enough sold");
         uint256 need = TOKENS_FOR_LIQUIDITY * 1 ether;
         uint256 have = raised[tokenId];
         uint256 shortfall = need - have;
```

**Why it stops the exploit.** The attack buys 820 tokens, which used to meet the unit-price threshold, then calls `enableUniswapV3Launch`. `sold[1]` is 820 and liquidity needs 835, so the new require reverts with `not enough sold` before any ETH moves. The run rolls back: the pool holds 0 and `otherRaised` stays 0. With the other reserve already credited, the same early launch leaves it at 20 ETH. After 15 more tokens are bought (835 sold, 835 ETH raised), the launch commits, the pool receives 835 ETH, and `otherRaised` is still 20 ETH.

**Provenance.** This is Pashov C-01's recommendation: gate `enableUniswapV3Launch` on the token's `totalSupply` so enough ETH has been paid to cover `token1Amount` ([Groupcoin security review](https://github.com/pashov/audits/blob/master/team/md/Groupcoin-security-review.md)). The reviewed tree is not public and the report has no fix commit. This reduction has no Groupcoin ERC20. `sold[tokenId]` is the tokens purchased, which is what `totalSupply` would count before the liquidity mint. Pricing here is 1 ETH per token, so the sold check is also an ETH-raised check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough.sol](patch/src/test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough.sol);
[test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough_patch.sol](test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_launch_takes_15_eth_from_the_other_token` (control, original code) | PASS: pool 835 ETH, other reserve 5 ETH, 820 sold |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not enough sold`; pool 0, `otherRaised` 0 |
| `test_patched_fullSaleLaunchesWithoutTheOtherReserve` (functionality) | PASS: launch at 820 reverts and the other reserve stays 20 ETH; after 835 sold the pool receives 835 ETH and the other reserve is still 20 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed factory. "Go to the fix" stops on the sold check that reverts with `not enough sold`.

## How to reproduce

```bash
cd 41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough.md
- Pashov Groupcoin review: https://github.com/pashov/audits/blob/master/team/md/Groupcoin-security-review.md
- Reviewed tree: https://github.com/ControlCplusControlV/groupcoin/tree/ebcf64a54fc9a028ae115425c770fa325c27138d
