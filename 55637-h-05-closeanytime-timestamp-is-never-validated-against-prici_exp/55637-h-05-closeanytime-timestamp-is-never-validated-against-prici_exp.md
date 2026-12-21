# Buffer `closeAnytime` never ties the user's close signature to the pricing timestamp

> **Vulnerability classes:** vuln/wrong-condition · vuln/timestamp-dependence · impact/loss-of-funds/direct-drain
>
> **Reproduction:** the test deploys the REAL audited Buffer v2.5 `BufferRouter` +
> `BufferBinaryOptions` + `BufferBinaryPool` and drives the real `closeAnytime` path. A user's
> valid close signature is paired by a malicious keeper with publisher pricing from a completely
> different time, settling the user's winning option at a stale, worthless price.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici.md -->
<!-- date: 2023-07 -->

## Root cause

`closeAnytime` verifies three independent signatures whose timestamps are **never required to
agree**:

- [`Validator.verifyCloseAnytime`](src/core/BufferRouter.sol) binds only
  `(assetPair, userSignInfo.timestamp, optionId)` — **not** the price.
- `Validator.verifyPublisher` binds `(assetPair, publisherSignInfo.timestamp, closingPrice)`.
- `unlock(...)` then settles using `publisherSignInfo.timestamp` and `closingPrice`.

Nothing ties `userSignInfo.timestamp` to `publisherSignInfo.timestamp`. A user signs a close
authorization for their option at a moment when the price is favorable, but their signature does
not constrain *which* price the settlement uses. With private keeper mode disabled, a malicious
keeper (or a front-runner) can pair the user's valid close signature with publisher pricing from
an entirely different, unfavorable time.

## Exploit walkthrough (numbers from the test)

- A user owns an ETH/USD call, strike `1000`, locking 100 USDC. They sign a close authorization
  at `T_user = 5000`, when the price was `1500` (deep ITM) — expecting the full 100 USDC payout.
- **Control:** an identical option closed *correctly* — publisher price `1500` at `T_user` —
  pays the full **100 USDC**, proving the option is a winner.
- **Exploit:** the keeper reuses the user's `T_user` close signature but pairs it with a genuine
  publisher signature for price `900` at a **different** timestamp `9000`. Because `900 < strike`
  and `closingTime (9000) >= expiration (4600)`, the option expires **worthless**.
- The user receives **0** instead of the 100 USDC they signed to collect — a total loss of their
  in-the-money payout, purely because the pricing timestamp was decoupled from their signature.

```mermaid
flowchart TD
    A["User signs close for optionId @ T_user=5000 (price was 1500, ITM)"] --> B[Keeper intercepts the user's close signature]
    B --> C["Pair it with publisher price 900 @ t=9000 (mismatched)"]
    C --> D{"require userTs == pricingTs?"}
    D -->|missing| E["settle at price 900 -> OTM -> worthless"]
    E --> F["User loses their full 100 USDC payout"]
```

## Fix

**Require the closeAnytime timestamp to match the pricing timestamp.** `closeAnytime` now skips a close unless `userSignInfo.timestamp` equals `publisherSignInfo.timestamp`, using the same `FailUnlock` / `continue` pattern as the function's other validation failures. Storage layout and the external interface are unchanged. The patched copies re-point relative imports so they compile from `patch/src`; those lines change no protocol logic.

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
+                closeParam.userSignInfo.timestamp !=
+                publisherSignInfo.timestamp
+            ) {
+                emit FailUnlock(
+                    params.optionId,
+                    params.targetContract,
+                    "Router: Timestamp mismatch"
+                );
+                continue;
+            }
+
             try
                 optionsContract.unlock(
```

**Why it stops the exploit.** The keeper still submits the user's close signature at timestamp 5000 with publisher pricing of 900 at timestamp 9000. The new check sees `5000 != 9000`, emits `FailUnlock`, and skips `unlock`. The victim option stays Active and pays 0 on that call. `run()` then hits `require(..., "victim option not worthless")` and reverts. A close whose user and publisher timestamps both equal 5000 still pays the full 100 USDC when the price is 1500.

**Provenance.** 0x52 recommended that the pricing-data timestamp and the closeAnytime timestamp be required to match ([audit report](https://github.com/solodit/solodit_content/blob/main/reports/0x52/2023-07-26-Buffer-v2.5.md)). Buffer's recorded response ([PR #4](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/pull/4/)) removed `setInPrivateKeeperMode` and made `_validateKeeper` always require `isKeeper[msg.sender]`. The auditor notes that change still leaves a malicious or compromised keeper able to pair mismatched timestamps, and later master `BufferRouter.closeAnytime` still does not compare the two timestamps. This patch applies the recommendation.

**Verified with Foundry.** The patched router is [patch/src/src/core/BufferRouter.sol](patch/src/src/core/BufferRouter.sol); the Playground exploit copy that deploys it is [patch/src/test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici.sol](patch/src/test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici.sol); [test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici_patch.sol](test/55637-h-05-closeanytime-timestamp-is-never-validated-against-prici_patch.sol) runs the same attack against the patched router.

```bash
cd 55637-h-05-closeanytime-timestamp-is-never-validated-against-prici_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H05_pricingTimestampDecoupledFromUserSignature` (control, original code) | PASS: intended payout 100 USDC; mismatched close pays 0; user loss 100 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim option not worthless`; replayed mismatched close leaves the option Active and pays 0 |
| `test_patched_matchingTimestampCloseStillPays` (honest close) | PASS: matching timestamps at price 1500 pay 100 USDC; matching timestamps at price 900 expire the option and pay 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `userSignInfo.timestamp != publisherSignInfo.timestamp` check in `closeAnytime`.

## Reproduction

- Registry PoC: `_shared/run-poc/run_poc.sh 55637-h-05-closeanytime-timestamp-is-never-validated-against-prici_exp -vvvvv`
- Real audited source under `src/` at commit `84b6060b4447b2550de595202e8820c7f515988b`.
