# StackingSalmon — ETH-priced native ante bricks the warn swap

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | StackingSalmon Borrower |
| **Finding** | Shieldify, AuditVault 52787 |
| **Vulnerable code** | `DEFAULT_ANTE` booked at the ETH price |
| **Harm** | 23.71 stable borrowed against 0.01 native. The warn swap reverts and the 0.01 stays stuck. |
| **Chain** | local synthetic |

## TL;DR

`DEFAULT_ANTE` is `0.01 ether`, a number that is meaningful if the native token is ETH at about 2371. On the deployment chain the native token is about 6.29. Borrowing multiplies the ante by 2371 and releases 23.71 stable. The warn path then asks the native swap for an ETH-priced minimum. The pool only pays the real native price, the swap reverts, and the 0.01 remains in the borrower with the debt still open. The same 0.01 swapped at 6.29 pays 0.0629 stable.

## The vulnerable code

```solidity
uint208 constant DEFAULT_ANTE = 0.01 ether;
uint216 constant CONSTRAINT_ANTE_MAX = 0.5 ether;

// @> VULN: books the chain native token at the ETH price, so the warn swap cannot clear it
uint256 debt = msg.value * ETH_PRICE / 1e18;
```

`warn` sends `ante / 4` into `NativeSwap` with `minStable = payout * ETH_PRICE / 1e18`. The pool's output is `msg.value * 6.29`. That output is below the ETH minimum, so the call reverts.

## Root cause

The ante constants and the liquidation quote assume the chain native token has ETH's price. The swap that is supposed to turn the ante into stable cannot clear an ETH-sized minimum, so the ante cannot be used to repay or to pay a warner.

## Preconditions

The borrower posts exactly `0.01 ether`. The stable pool will release `0.01 * 2371`. The native swap quotes at 6.29 per token. No governance change of the ante is available in this reduction. The cap `CONSTRAINT_ANTE_MAX` of `0.5 ether` still allows the 0.01 ante.

## Attack walkthrough

1. `borrow` with 0.01 native books debt `23710000000000000000` and transfers that much stable.
2. `warn` tries to swap 0.0025 native for at least `0.0025 * 2371` stable.
3. The pool would pay `0.0025 * 6.29`. The slippage check reverts.
4. The borrower still holds 0.01 native, and the 23.71 debt is still outstanding.
5. A control swap of 0.01 at the native price returns `62900000000000000` stable.

## Diagrams

```mermaid
flowchart TD
    A["Post DEFAULT_ANTE of 0.01 native"] --> B["VULN: debt booked at 2371"]
    B --> C["23.71 stable is borrowed"]
    C --> D["Warn swap demands the ETH minimum"]
    D --> E["Swap reverts and 0.01 stays stuck"]
    E --> F["Native-priced control pays 0.0629"]
```

## Impact

Lenders are out 23.71 stable collateralized by 0.01 of a token worth 0.0629. The warn swap that should start liquidation cannot run, so the ante stays stuck in the borrower and the debt is not repaid. Pricing the same native token at 6.29 lets the swap complete.

## Remediation

Do not hardcode an ETH-sized ante. Price the chain native token, or let governance set the ante and its maximum without assuming ETH.

## Fix

**Price the chain native token at its own rate in borrow and warn.** `borrow` books
`msg.value * NATIVE_PRICE / 1e18` and `warn` sets `minStable` from the same native price
(`629e16`). `DEFAULT_ANTE`, `CONSTRAINT_ANTE_MAX`, the storage layout, and the external
interface are unchanged.

```diff
     function borrow() external payable {
         require(msg.value == DEFAULT_ANTE, "ante");
         require(DEFAULT_ANTE <= CONSTRAINT_ANTE_MAX, "cap");
-        // @> VULN: books the chain native token at the ETH price, so the warn swap cannot clear it
-        uint256 debt = msg.value * ETH_PRICE / 1e18;
+        // FIX: book the chain native token at its own price, not the ETH price
+        uint256 debt = msg.value * NATIVE_PRICE / 1e18;
         anteOf[msg.sender] = msg.value;
         debtOf[msg.sender] = debt;
         stable.transfer(msg.sender, debt);
     }

     function warn(address borrower) external {
         uint256 payout = anteOf[borrower] / 4;
-        uint256 minStable = payout * ETH_PRICE / 1e18;
+        uint256 minStable = payout * NATIVE_PRICE / 1e18;
         swapper.swap{value: payout}(minStable);
     }
```

**Why it stops the exploit.** The run posts `0.01` native and checks that the booked debt is
`23710000000000000000`. With the fix, `borrow` releases `62900000000000000` stable
(`0.01 * 6.29`). `require(debtTaken == N, "debt")` reverts, the run is rolled back, the
borrower pool still holds the `23.71` it was minted, and no ante is locked. `warn` would
also clear: a quarter of the ante asks for `0.0025 * 6.29`, which the pool pays.

**Provenance.** Shieldify H-01 recommends a governance function for the ante and max ante
rather than hardcoding new values
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/StackingSalmon-Security-Review.md);
the [PDF](https://github.com/shieldify-security/audits-portfolio/blob/main/reports/StackingSalmon-Security-Review.pdf)
lists Fixes Review Commit `7360ac5340e328736944902f599d78bd2b35b364` and team response
Fixed). `cryptovash/sammin-core` returns 404, so the shipped source could not be read. This
reduction has no Factory, and `Exploit` deploys `Borrower`, so a constructor governor would
be the attacker and `run()` never updates the ante. Unused setters would leave the
ETH-priced quotes in place. The patch applies the recommendation's intent — stop treating
the chain native token as ETH — by using `NATIVE_PRICE`, which the file already defines.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea.sol](patch/src/test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea.sol);
[test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea_patch.sol](test/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_eth_priced_warn_sticks_the_ante` (control, original code) | PASS: debt booked 23710000000000000000, ante stuck 10000000000000000, control out 62900000000000000 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `debt`; pool keeps 23710000000000000000, attacker holds 0 |
| `test_patched_borrowAndWarnStillWork` (functionality) | PASS: 0.01 native borrows 62900000000000000; warn swap pays 15725000000000000 and leaves 0.0075 native |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed borrower. "Go to the fix" stops on the debt line that now uses the
native price.

## How to reproduce

```bash
cd 52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52787-h-01-incorrect-assumptions-about-chain-native-token-will-hea.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/StackingSalmon-Security-Review.md
- Constants at the audited commit: https://github.com/cryptovash/sammin-core/blob/c49807ae2965cf6d121a10507a43de1d64ba1e70/core/src/libraries/constants/Constants.sol
