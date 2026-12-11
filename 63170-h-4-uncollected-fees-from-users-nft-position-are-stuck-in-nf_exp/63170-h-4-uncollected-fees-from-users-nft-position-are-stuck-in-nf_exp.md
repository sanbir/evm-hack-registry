# Ammplify: A user's 100+100 uncollected UniV3 position fees are collected by the decomposer and swept

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf.md -->

## Root cause

A user's 100+100 uncollected UniV3 position fees are collected by the decomposer and swept to caller==NFTManager, but decomposeAndMint never forwards them, so the user permanently loses those fees (stranded in NFTManager).

```solidity
        _currentTokenRequester = msg.sender;

        // Decompose the Uniswap V3 position
        assetId = DECOMPOSER.decompose(positionId, isCompounding, minSqrtPriceX96, maxSqrtPriceX96, rftData);

        // Clear the token requester context
```

## Why it's exploitable here

A user's 100+100 uncollected UniV3 position fees are collected by the decomposer and swept to caller==NFTManager, but decomposeAndMint never forwards them, so the user permanently loses those fees (stranded in NFTManager).

## Attack path

```mermaid
flowchart TD
  S0["ERC721 already-minted guard"]
  S1["Decompose sweeps fees to manager"]
  S2["Emit decompose-and-mint event"]
  S3["Fixed NFTManager variant"]
  S4["Immutable decomposer reference"]
  H["A user's 100+100 uncollected UniV3 position fees are collected by the "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L95** — ERC721 already-minted guard: Setup: reverts if `tokenId` was already minted before wrapping the position into a new NFT.
2. **L201** — Decompose sweeps fees to manager: Root cause: `decompose` sweeps the position's uncollected fees to this NFTManager, but `decomposeAndMint` never forwards them to the user.
3. **L214** — Emit decompose-and-mint event: Emits the decompose/mint event — with no accompanying fee transfer, so the collected fees stay stranded.
4. **L222** — Fixed NFTManager variant: Setup: `NFTManagerFixed`, the patched contract that does forward the collected fees to the user.
5. **L223** — Immutable decomposer reference: Setup: immutable `DECOMPOSER` used to unwind the UniV3 position.
6. **L226** — Internal supply counter: Setup: `_currentSupply` tracks the number of minted asset NFTs.
7. **L236** — Constructor stores decomposer: Setup: constructor records the `DECOMPOSER` address.

## Fix

**Settle decompose residuals through NFTManager's tokenRequestCB and forward them to the user.** The decomposer no longer just transfers the collected fees to its caller: it settles them with `RFTLib.settle` (transfer, then call the payer's `tokenRequestCB` with the amount as a negative request), and `NFTManager.tokenRequestCB` forwards whatever the `DECOMPOSER` reports to `_currentTokenRequester`, the user who called `decomposeAndMint`. NFTManager's storage layout and the `decomposeAndMint` interface are unchanged. This is the fix Ammplify shipped for this issue ([PR #38](https://github.com/itos-finance/Ammplify/pull/38), [commit b347813](https://github.com/itos-finance/AmmplifyPublic/commit/b347813eb5695508b57de5080f654257b655a434)).

```diff
         uint256 residual = IERC20(token).balanceOf(address(this));
         if (residual > 0) {
-            TransferHelper.safeTransfer(token, caller, residual); // sends fees to caller == NFTManager
+            RFTLib.settle(caller, token, residual); // FIX: pays caller == NFTManager, then reports it via tokenRequestCB
         }
     }
 }
```

```diff
-        _currentTokenRequester = msg.sender;
+        _currentTokenRequester = msg.sender; // also who tokenRequestCB sends the decompose residuals to
 
         // Decompose the Uniswap V3 position
         assetId = DECOMPOSER.decompose(positionId, isCompounding, minSqrtPriceX96, maxSqrtPriceX96, rftData);
 
         // Clear the token requester context
-        _currentTokenRequester = address(0); // @> swept uncollected fees now sit in NFTManager; decomposeAndMint never forwards them to msg.sender (no residual transfer, RFTPayer unused)
+        _currentTokenRequester = address(0); // FIX: the swept fees were already forwarded to msg.sender in tokenRequestCB
```

```diff
         emit PositionDecomposedAndMinted(positionId, assetId, tokenId, msg.sender);
+    }
+
+    // FIX: NFTManager is an RFTPayer (ERC165), so the decomposer settles residuals through this callback.
+    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
+        return interfaceId == type(IRFTPayer).interfaceId || interfaceId == type(IERC165).interfaceId;
+    }
+
+    // FIX: residuals the decomposer settles with us are forwarded to the user who called decomposeAndMint.
+    function tokenRequestCB(address[] calldata tokens, int256[] calldata requests, bytes calldata)
+        external
+        returns (bytes memory)
+    {
+        require(msg.sender == address(DECOMPOSER), "OnlyDecomposer");
+        for (uint256 i = 0; i < tokens.length; ++i) {
+            if (requests[i] < 0) {
+                TransferHelper.safeTransfer(tokens[i], _currentTokenRequester, uint256(-requests[i]));
+            }
+        }
+        return "";
     }
 }
```

The patched file also adds `IERC165`, `IRFTPayer` and a minimal `RFTLib.settle` double (one token per call: transfer, then `tokenRequestCB` if the payer advertises `IRFTPayer` through ERC165) at the end of the file; see [patch/fix.diff](patch/fix.diff).

**Why it stops the exploit.** The fees were stranded because the decomposer's sweep was a bare transfer to NFTManager and `decomposeAndMint` never passed them on. With the fix, each sweep is followed by a `tokenRequestCB` call from the decomposer, and NFTManager sends the reported amount straight to the user while `_currentTokenRequester` is still set. In the same run the user ends with 100e18 FEE0 and 100e18 FEE1 and NFTManager with 0, so the exploit's check that the user received nothing fails with `user unexpectedly received fees` and the run reverts: 0 LOCKED-FEES are marked at the sink (200e18 on the original code).

**Provenance.** Sherlock issue [#238](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/238) suggests either sending the residuals to `msg.sender` after decomposing or using the `RFTPayer` interface from the decomposer to NFTManager. Ammplify took the second route in PR #38: in `UniV3Decomposer` the residual `TransferHelper.safeTransfer(token, caller, residual)` became one `RFTLib.settle(caller, tokens, residuals, "")`, and `NFTManager.tokenRequestCB` gained a branch that forwards negative requests from the `DECOMPOSER` to `_currentTokenRequester`. The patch makes the same change in the PoC's model. Differences, all forced by the model: the real sweep runs inside the decomposer's own `tokenRequestCB` (called by the MakerFacet), while the model has no MakerFacet and sweeps in `decompose`; `RFTLib.settle` is a minimal one-token double of Itos Commons' version; and NFTManager gets the ERC165 `supportsInterface` the real contract inherits from `RFTPayer`/`ERC721` but the double did not have. With no MakerFacet in the model, the new callback accepts only the decomposer. The unchanged `NFTManagerFixed` control contract (it forwards balances itself) is left as is.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf.sol](patch/src/test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf.sol); [test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_patch.sol](test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test, [test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_exp.sol](test/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_exp.sol).

```bash
cd evm-hack-registry/63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_uncollectedFeesStuckInNFTManager` (control, original code) | PASS: the user gets 0 + 0, NFTManager keeps 100e18 FEE0 + 100e18 FEE1, 200e18 LOCKED-FEES marked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `user unexpectedly received fees`, 0 LOCKED-FEES; replayed outside the wrapper the user holds 100e18 FEE0 and 100e18 FEE1 and NFTManager 0 |
| `test_patched_decomposeAndMintStillMints` (functionality) | PASS: NFT 0 is minted to the user for asset 1, fees are forwarded, and a position with no fees decomposes and mints with no callback |
| `test_patched_callbackOnlyFromDecomposer` (functionality) | PASS: `tokenRequestCB` from any other address reverts `OnlyDecomposer` and moves nothing; a plain (non-`RFTPayer`) caller of the decomposer is still paid by transfer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" highlights the transfer in `tokenRequestCB` that forwards the fees to the user.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63170-h-4-uncollected-fees-from-users-nft-position-are-stuck-in-nf_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A user's 100+100 uncollected UniV3 position fees are collected by the decomposer and swept to caller==NFTManager, but decomposeAndMint never**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
