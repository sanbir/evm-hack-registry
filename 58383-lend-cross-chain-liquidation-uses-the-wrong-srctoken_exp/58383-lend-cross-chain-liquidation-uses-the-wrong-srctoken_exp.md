# LEND: cross-chain liquidation uses the wrong `srcToken`

> **Vulnerability classes:** vuln/logic · vuln/dos · vuln/cross-chain
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the settlement leg `_handleLiquidationSuccess` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/720 -->

## Root cause

On the destination chain, `_handleLiquidationSuccess` looks up the borrow position by passing `payload.srcToken` to `findCrossChainCollateral`. But `payload.srcToken` carries the destination chain's borrowed token (`params.borrowedAsset`), while `crossChainCollaterals[...].srcToken` was stored as the **source** chain's underlying — so even for the "same" asset (e.g. USDC) the addresses differ and the match fails. The vulnerable settlement code, reproduced verbatim:

```solidity
    function _handleLiquidationSuccess(LZPayload memory payload) private {
        // Find the borrow position on Chain B to get the correct srcEid
        address underlying = lendStorage.lTokenToUnderlying(payload.destlToken);

        // Find the specific collateral record
        (bool found, uint256 index) = lendStorage.findCrossChainCollateral(
            payload.sender,
            underlying,
            currentEid, // srcEid is current chain
            0, // We don't know destEid yet, but we can match on other fields
            payload.destlToken,
@>          payload.srcToken
        );

        require(found, "Borrow position not found");
        // ...
```

`findCrossChainCollateral` matches on all four discriminators (`srcEid`, `destEid`, `borrowedlToken`, `srcToken`). Every field lines up except `srcToken`, so `found` is `false`, and `require(found, "Borrow position not found")` reverts the settlement.

## Why it's exploitable here

Following the finding's flow with concrete values (`DEBT = 1000e18`, `SEIZE_AMOUNT = 1000e18`, `currentEid = 2`):

1. A borrower has a cross-chain borrow of `1000e18` recorded on the settlement chain; the stored record's `srcToken` is Chain A's USDC (`usdcA`).
2. A liquidator triggers the cross-chain liquidation. Chain A **seizes** `1000e18` of the borrower's collateral — this leg is already committed and irreversible.
3. The settlement leg runs `_handleLiquidationSuccess` with `payload.srcToken = usdcB` (Chain B's USDC, `params.borrowedAsset`), **not** `usdcA`.
4. `findCrossChainCollateral` matches every field except `srcToken` (`usdcB != usdcA`), returns `(false, 0)`, and `require(found)` reverts.
5. The debt stays at `1000e18` while the seized `1000e18` collateral is gone — the borrower loses collateral with no debt relief and the protocol carries the bad debt. The reproduction parks the seized `1000e18` at `SINK` and asserts it stuck; a positive control with `srcToken = usdcA` settles and clears the debt to `0`, proving `srcToken` is the sole cause.

## Attack path

```mermaid
flowchart TD
  S0["Finder queried with wrong srcToken"]
  S1["Load the matched collateral record"]
  S2["Repay the located borrow"]
  S3["Enter internal repay routine"]
  S4["Map destlToken to underlying"]
  H["No position found: settlement reverts — collateral seized on Chain A, debt uncleared, funds stuck"]
  S0 -->|"correct srcToken (positive control)"| S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S0 -->|"buggy srcToken (real pipeline)"| H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xe3a787a4…`:

1. **L189** — Finder queried with wrong srcToken: Root cause: findCrossChainCollateral gets payload.srcToken (Chain B's token) as srcToken, yet the stored record holds Chain A's token, so no position matches.
2. **L199** — Load the matched collateral record: Reads the borrower's collateral array to pull the matched record's srcEid — a line reached only after a position actually matched.
3. **L204** — Repay the located borrow: On a genuine match, forwards the borrower, amount and srcEid into the internal repay that clears the cross-chain debt.
4. **L214** — Enter internal repay routine: The repay routine receives the borrower, amount, destlToken and srcEid needed to settle the outstanding cross-chain borrow.
5. **L218** — Map destlToken to underlying: The destlToken parameter resolves to the destination-chain underlying so the matched record's principle can be reduced to zero.
6. **L237** — Seized-collateral loss sink: Setup: seized collateral is parked at this SINK; when the buggy settlement reverts it yields no debt relief, giving the measurable loss.

## Fix

**Translate payload.srcToken to the Chain A token before looking up the borrow.** In
`_handleLiquidationSuccess` the last argument to `findCrossChainCollateral` becomes
`lendStorage.crossChainAssetMap(payload.srcToken, currentEid)`: the token in the payload is Chain B's
borrowed token, and the map returns the Chain A token that the borrow record stores as `srcToken`. The
PoC's `LendStorage` double gets the `crossChainAssetMap` mapping that LEND's `LendStorage` has (appended
after its last variable), filled when a borrow record is written. Nothing else changes: the finder, the
record layout and the router's interface are as before.

```diff
     mapping(address => address) public lTokenToUnderlying;
+    // FIX: Chain B underlying => source-chain eid => Chain A underlying, as LEND's LendStorage.crossChainAssetMap
+    mapping(address => mapping(uint256 => address)) public crossChainAssetMap;
 
     function addCrossChainCollateral(address user, address underlying, Borrow memory newCollateral) external {
         crossChainCollaterals[user][underlying].push(newCollateral);
+        crossChainAssetMap[underlying][newCollateral.srcEid] = newCollateral.srcToken; // FIX: model stand-in for the owner's market pairing
     }
 
             currentEid, // srcEid is current chain
             0, // We don't know destEid yet, but we can match on other fields
             payload.destlToken,
-            payload.srcToken // @> VULN: passes the destination chain's borrowed token as srcToken; the stored record's srcToken is the SOURCE chain token, so the match fails and the liquidation reverts
+            lendStorage.crossChainAssetMap(payload.srcToken, currentEid) // FIX: translate Chain B's borrowed token to the Chain A token the record stores as srcToken
         );
```

**Why it stops the exploit.** The settlement failed because the lookup compared the record's
`srcToken` (`USDC.a`) with the payload's `USDC.b`. With the fix the lookup receives
`crossChainAssetMap(USDC.b, currentEid) = USDC.a`, the record matches, and the handler repays the
borrow: the payload the liquidation pipeline produces clears the 1000e18 debt, so the 1000e18 of
collateral seized on Chain A now comes with debt relief. In the PoC's `run()` this settlement no
longer reverts; `run()` then makes its positive-control call with `srcToken = USDC.a`, which the
fixed lookup maps to nothing, and that call reverts with `Borrow position not found`. The whole run
rolls back and 0 COLL stays at the sink.

**Provenance.** Issue [#720](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/720)
(Sponsor Confirmed, Will Fix) has an empty Mitigation section. Its duplicates give one:
[#166](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/166) replaces
`payload.srcToken` with `lendStorage.crossChainAssetMap(payload.srcToken, currentEid)`, and
[#374](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/374) says to use
Chain A's borrowed token instead. Sherlock lists a fix commit (`tenfinance/Lend-V2@6730048`), but that
repository is not public, so the shipped change could not be checked; the patch follows #166. In LEND
the owner fills `crossChainAssetMap` when markets are paired; this model has no admin step, so the
patched `addCrossChainCollateral` records the pair when it writes a borrow record. The map is read
with `currentEid`, as in #166; in this model that is the record's `srcEid` (the same call already
passes `currentEid` as the source eid). In a real deployment the key is the eid of Chain A, where the
`LiquidationSuccess` message comes from; the eid arguments of this call are separate findings
([#352](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/352),
[#979](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/979)).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken.sol](patch/src/test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken.sol);
[test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken_patch.sol](test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken_patch.sol)
runs the same `Exploit` against it and replays the settlement step by step.

```bash
cd 58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `testFinding58383` (control, original code) | PASS: settlement reverts, debt stays 1000e18, 1000e18 COLL stuck at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Borrow position not found` on its control call, 0 COLL at the sink; replayed step by step, the pipeline's payload clears the debt to 0 alongside the 1000e18 seize |
| `test_patched_partialLiquidationRepaysMatchedBorrow` (functionality) | PASS: map pairs USDC.b with USDC.a; a 400e18 then a 600e18 settlement leave 600e18 then 0; a borrower with no record still reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `findCrossChainCollateral` call
whose last argument now goes through `crossChainAssetMap`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **the buggy settlement reverts on `require(found)`, the debt stays at `1000e18`, and the seized `1000e18` collateral is stuck at `SINK` with no debt relief**, while the positive control with the correct `srcToken` clears the debt to `0`. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
