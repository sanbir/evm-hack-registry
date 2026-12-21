# Buffer market direction is chosen at close, guaranteeing a winning trade

> **Vulnerability classes:** vuln/signature/replay · impact/loss-of-funds/locked-funds · reward-accounting
>
> **Reproduction:** the test deploys the REAL audited Buffer v2.5 `BufferRouter` +
> `BufferBinaryOptions` + `BufferBinaryPool` and drives the real `closeAnytime` path with
> private keeper mode disabled. Because the trade DIRECTION is never committed on-chain at open,
> the trader signs whichever direction is winning after seeing the closing price — draining LP
> funds on a trade that should have lost.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep.md -->
<!-- date: 2023-07 -->

## Root cause

Neither the `QueuedTrade` nor the `Option` struct stores the market direction (`isAbove`). The
direction is only supplied and checked at close time, in
[`BufferRouter.closeAnytime`](src/core/BufferRouter.sol):

```solidity
if (!Validator.verifyMarketDirection(params, queuedTrade, optionInfo.signer)) {
    emit FailUnlock(params.optionId, params.targetContract, "Router: Wrong market direction");
    continue;
}
```

`verifyMarketDirection` only checks that `params.isAbove` matches a signature from
`optionInfo.signer` — which is the trader's **own** 1CT key. Since the direction was never
committed at open, and the trader controls their own signing key, they simply observe the
closing price and sign whichever direction wins. With private keeper mode disabled the trader
can call `closeAnytime` themselves.

## Exploit walkthrough (numbers from the test)

- An LP seeds the pool with 1,000 USDC. A trader opens an ETH/USD option, strike `1000`, locking
  100 USDC. The closing price ends **below** strike at `900`.
- **Honest control:** a trader who had committed to a call (`isAbove = true`) loses — the option
  is out-of-the-money and expires worthless, paying **0**.
- **Exploit:** on an identical option at the identical price, the attacker signs a **put**
  (`isAbove = false`) at close. Now `!isAbove && closingPrice < strike` is true, so the option is
  in-the-money and pays the **full 100 USDC**.
- The attacker wins on every trade regardless of price direction, draining LP funds risk-free.

```mermaid
flowchart TD
    A["Open option, strike 1000 (direction NOT committed on-chain)"] --> B["Closing price = 900 (below strike)"]
    B --> C{"Attacker signs the winning side at close"}
    C -->|"isAbove=false (put)"| D["ITM -> full 100 USDC paid to attacker"]
    C -.->|"isAbove=true (call) — an honest commit"| E["OTM -> 0"]
```

The negative control (an honest committed call paying 0 at the same price) proves the win comes
purely from choosing the direction after the outcome is known.

## Fix

**Require a keeper on every open and close, even if private mode is toggled off.** `_validateKeeper` now requires `isKeeper[msg.sender]`. `closeAnytime`, `executeOptions`, and `openTrades` keep the same signatures. The `isInPrivateKeeperMode` flag and `setInPrivateKeeperMode` stay so storage layout and this PoC's constructor are unchanged; the flag is no longer read. This is the keeper check Buffer shipped ([PR #4](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/pull/4), commit [`80ebd95`](https://github.com/Buffer-Finance/Buffer-Protocol-v2_5/commit/80ebd9563bf255c421e60d85ee040b859330fa8d)).

```diff
     function _validateKeeper() private view {
-        require(
-            !isInPrivateKeeperMode || isKeeper[msg.sender],
-            "Keeper: forbidden"
-        );
+        require(isKeeper[msg.sender], "Keeper: forbidden");
     }
```

**Why it stops the exploit.** `run()` still seeds the honest call and still calls `closeAnytime` from the `Exploit`, which is the router admin and is not a keeper. `_validateKeeper` now reverts with `Keeper: forbidden` before any direction signature is read. The revert unwinds `run()`: the attacker USDC balance stays 0 and the LP pool still holds 1,000 USDC. A registered keeper can still close an honest committed call; with the price below strike that call expires and pays 0.

**Provenance.** 0x52 recommended committing `hash(direction, salt)` at open and revealing it at close. Buffer instead mitigated H-03 in PR #4 by removing the private-keeper toggle and making `_validateKeeper` always require a keeper. The patch applies that shipped keeper check. The earlier short Fix paragraph in this write-up mixed the auditor's hash-commit idea with PR #4; the verified change is the keeper check above. The patched `BufferRouter` re-points relative imports so it compiles from `patch/src`; those lines change no logic.

**Verified with Foundry.** The patched router is [patch/src/src/core/BufferRouter.sol](patch/src/src/core/BufferRouter.sol); the Playground exploit copy that deploys it is [patch/src/test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep.sol](patch/src/test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep.sol); [test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep_patch.sol](test/55635-h-03-market-direction-signature-can-be-abused-if-privatekeep_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_H03_chooseWinningDirectionAtClose` (control, original code) | PASS: honest committed call pays 0; attacker choosing the winning put at close receives 100 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Keeper: forbidden`; attacker USDC 0; pool USDC 1,000 |
| `test_patched_keeperClosesHonestCall` (functionality) | PASS: a registered keeper closes the honest call; the option expires and pays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on `require(isKeeper[msg.sender], "Keeper: forbidden")` inside `_validateKeeper`.

## Reproduction

- Registry PoC: `_shared/run-poc/run_poc.sh 55635-h-03-market-direction-signature-can-be-abused-if-privatekeep_exp -vvvvv`
- Real audited source under `src/` at commit `84b6060b4447b2550de595202e8820c7f515988b`.
