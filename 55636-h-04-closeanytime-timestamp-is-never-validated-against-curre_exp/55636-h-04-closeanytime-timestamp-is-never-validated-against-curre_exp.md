# Buffer `closeAnytime` never validates the closing timestamp against the current time

> **Vulnerability classes:** vuln/wrong-condition · vuln/timestamp-dependence · impact/loss-of-funds/direct-drain · novelty/variant
>
> **Reproduction:** the test deploys the REAL audited Buffer v2.5 `BufferRouter` +
> `BufferBinaryOptions` + `BufferBinaryPool` and drives the real `closeAnytime` path with
> private keeper mode disabled. A currently out-of-the-money option is settled using a STALE,
> favorable price signature from the past — collecting the full locked amount from LPs.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre.md -->
<!-- date: 2023-07 -->

## Root cause

In [`BufferRouter.closeAnytime`](src/core/BufferRouter.sol) the closing time handed to the
options contract is taken straight from the publisher (pricing) signature and is **never
checked against `block.timestamp`**:

```solidity
optionsContract.unlock(
    params.optionId,
    params.closingPrice,
    publisherSignInfo.timestamp,   // @> used as the closing time — never validated vs now
    params.isAbove
)
```

The publisher (price oracle) continuously signs `(assetPair, timestamp, price)` tuples. Because
`closeAnytime` never requires `publisherSignInfo.timestamp` to be anywhere near the current
time, a trader (or, per the finding, a malicious/compromised keeper) can present ANY historical
price signature the oracle ever produced. They simply pick the one most favorable to them.

## Exploit walkthrough (numbers from the test)

- An LP seeds the pool with 1,000 USDC. A trader opens an ETH/USD call, strike `1000`, locking
  100 USDC. Time now is far past expiry (`block.timestamp = 50000`, `expiration = 4600`).
- **Honest close (control):** at the current fair price of `900` (below strike) the option is
  worthless — it expires and pays **0**.
- **Exploit:** the attacker submits a stale publisher signature for price `1500` (deep ITM)
  stamped at `t = 4700`. `closeAnytime` accepts it despite `4700 << 50000`, and because
  `closingTime (4700) >= expiration (4600)` the option exercises for the **full 100 USDC**.
- The pool pays out the full 100 USDC of LP liquidity on an option that is worthless at the
  real current price.

```mermaid
flowchart TD
    A["Option is worthless now (price 900 < strike 1000)"] --> B[Attacker holds a stale publisher sig: price 1500 @ t=4700]
    B --> C["closeAnytime(publisherSignInfo.timestamp = 4700)"]
    C --> D{"block.timestamp check?"}
    D -->|none| E["unlock(closingTime = 4700, price = 1500)"]
    E --> F["ITM -> full 100 USDC paid to attacker"]
```

The negative control in the test (an honest close at the current price paying 0) proves the
payout comes purely from the unvalidated stale timestamp.

## Fix

**Reject closeAnytime prices whose timestamp is not near the current time.** `closeAnytime` now requires `publisherSignInfo.timestamp` to be within `MAX_DELAY_FOR_ASSET_PRICE` (1 minute) of `block.timestamp`, the same freshness window `verifyTrade` already uses for publisher prices. Storage layout and the external interface are unchanged.

```diff
             if (
                 !Validator.verifyMarketDirection(
                     params,
                     queuedTrade,
                     optionInfo.signer
                 )
             ) {
                 emit FailUnlock(
                     params.optionId,
                     params.targetContract,
                     "Router: Wrong market direction"
                 );
                 continue;
             }
 
+            if (
+                block.timestamp < publisherSignInfo.timestamp ||
+                block.timestamp - publisherSignInfo.timestamp >
+                MAX_DELAY_FOR_ASSET_PRICE
+            ) {
+                emit FailUnlock(
+                    params.optionId,
+                    params.targetContract,
+                    "Router: Invalid publisher signature timestamp"
+                );
+                continue;
+            }
+
             try
                 optionsContract.unlock(
                     params.optionId,
                     params.closingPrice,
                     publisherSignInfo.timestamp,
                     params.isAbove
                 )
```

**Why it stops the exploit.** The attacker still submits a publisher price of 1500 signed at `t = 4700` while `block.timestamp` is 50000. The new check sees a 45300-second delay, which is above the 60-second window, emits `FailUnlock`, and skips `unlock()`. `run()` then reverts with `not exercised`. The option stays Active, the attacker receives 0 USDC, and the LP pool does not pay the 100 USDC locked amount. An honest close at the current timestamp still expires a 900-price call for 0 and still pays an in-the-money call the full locked amount.

**Provenance.** 0x52 recommended validating that the exercise timestamp is within some margin of the current timestamp ([report](https://github.com/solodit/solodit_content/blob/main/reports/0x52/2023-07-26-Buffer-v2.5.md)). Buffer's response ([PR #4](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/pull/4/)) only removed the ability to disable private keeper mode. Later `BufferRouter` sources still pass `publisherSignInfo.timestamp` into `unlock()` with no freshness check, so a keeper can still settle against a stale price. This patch implements the auditor's recommendation and reuses the router's existing `MAX_DELAY_FOR_ASSET_PRICE`.

**Verified with Foundry.** The patched copies are [patch/src/src/core/BufferRouter.sol](patch/src/src/core/BufferRouter.sol) and [patch/src/test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre.sol](patch/src/test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre.sol); [test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre_patch.sol](test/55636-h-04-closeanytime-timestamp-is-never-validated-against-curre_patch.sol) runs the same `Exploit` against them.

```bash
cd 55636-h-04-closeanytime-timestamp-is-never-validated-against-curre_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H04_settleInThePastWithStalePrice` (control, original code) | PASS: stale timestamp pays 100 USDC; honest current-price close pays 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not exercised`; attacker 0 USDC; replayed stale close leaves the option Active |
| `test_patched_freshTimestampCloseStillWorks` (honest close) | PASS: current-timestamp OTM close pays 0 and expires; ITM close pays 100 USDC |
| `test_patched_windowBoundaryAndLaterHonestClose` (functionality) | PASS: a 60-second-old ITM timestamp still pays; a stale timestamp leaves the option Active so a later honest close can expire it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the new `closeAnytime` check that rejects a publisher timestamp more than 60 seconds from `block.timestamp`.

## Reproduction

- Registry PoC: `_shared/run-poc/run_poc.sh 55636-h-04-closeanytime-timestamp-is-never-validated-against-curre_exp -vvvvv`
- Real audited source under `src/` at commit `84b6060b4447b2550de595202e8820c7f515988b`.
