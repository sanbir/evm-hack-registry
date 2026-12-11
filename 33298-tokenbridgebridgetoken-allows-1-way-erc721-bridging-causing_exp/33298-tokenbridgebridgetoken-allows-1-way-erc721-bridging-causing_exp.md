# Linea TokenBridge — ERC721 becomes permanently one-way
<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing.md -->
<!-- date: 2024-05 -->
> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/dos/frozen-funds
## Key info
| Field | Value |
|---|---|
| Loss | NFT stays permanently locked in L1 bridge |
| Chain | Local synthetic |
## TL;DR
The ERC20 bridge accepts an ERC721 because both expose a `transferFrom`-shaped call. The NFT is locked and represented as one fungible unit, but the return flow cannot release it.
## The vulnerable code
```solidity
IERC721Like(token).transferFrom(msg.sender, address(this), amount); // @> VULN: an ERC721 is accepted as an ERC20 bridge asset and becomes one-way.
```
## Attack walkthrough
The PoC bridges NFT ID 5, confirms bridge ownership and one L2 unit, catches the failed return path, then asserts ownership is still the bridge.
## Diagrams
```mermaid
sequenceDiagram
    participant U as User
    participant B as L1 TokenBridge
    U->>B: bridge NFT ID 5
    B-->>U: mint 1 fungible unit
    U->>B: bridge back
    B-->>U: revert
```
## Remediation
Reject unsupported token standards by requiring ERC20 `decimals` success or robust interface detection.
## Fix

**Reject tokens without decimals() instead of assuming 18.** `bridgeToken` now reads the token's
`decimals()` through `_safeDecimals`, which reverts with `DecimalsAreUnknown(token)` when the call
fails. This is the fix Linea shipped
([commit 35c7807](https://github.com/Consensys/zkevm-monorepo/commit/35c7807756ccac2756be7da472f5e6ce0fd9b16a),
PR 3249): before it, `_safeDecimals` fell back to 18 for any token that did not answer. The
transfer line, the storage layout and the external interface are unchanged.

```diff
     function bridgeToken(address token, uint256 amount, address recipient) external {
         IERC721Like(token).transferFrom(msg.sender, address(this), amount); // @> VULN: an ERC721 is accepted as an ERC20 bridge asset and becomes one-way.
+        _safeDecimals(token); // FIX: the bridged token's metadata needs decimals(); an ERC721 has none, so the whole call reverts
         l2Balance[token][recipient] += 1;
     }
     function bridgeBack(address, uint256, address) external pure { revert("SafeERC20: low-level call failed"); }
+
+    error DecimalsAreUnknown(address token);
+
+    // FIX (Linea 35c7807): no fallback to 18 decimals; a token without decimals() is rejected.
+    function _safeDecimals(address _token) internal view returns (uint8) {
+        (bool success, bytes memory data) = _token.staticcall(abi.encodeWithSignature("decimals()"));
+
+        if (success && data.length == 32) {
+            return abi.decode(data, (uint8));
+        }
+
+        revert DecimalsAreUnknown(_token);
+    }
```

**Why it stops the exploit.** An ERC721's `transferFrom(from, to, tokenId)` has the same shape as
the ERC20 call, so the transfer of NFT ID 5 into the bridge still succeeds. ERC20 tokens expose
`decimals()`, ERC721 tokens do not, so the next step, `_safeDecimals`, fails its `decimals()`
call and reverts with `DecimalsAreUnknown(nft)`. The revert undoes the transfer: the user keeps
NFT ID 5, the bridge holds nothing and no fungible L2 unit is credited. ERC20s that report their
decimals bridge as before.

**Provenance.** Cyfrin's recommended mitigation (make `_safeDecimals` revert when the call fails;
ERC165 detection was the alternative, but not every NFT supports it), shipped by Linea in commit
35c7807. The public result is `_safeDecimals` in
[Consensys/linea-contracts `TokenBridge.sol`](https://github.com/Consensys/linea-contracts/blob/b17e7c79b5/contracts/tokenBridge/TokenBridge.sol);
the previous version ended in `return success && data.length == 32 ? abi.decode(data, (uint8)) : 18;`.
In the real bridge, `bridgeToken` calls `_safeDecimals` after `safeTransferFrom`, when it builds the
metadata for a token's first bridging. The PoC's reduced `TokenBridge` sends no metadata, so the
patch adds the shipped function as is and calls it at the same point, right after the transfer.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing.sol](patch/src/test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing.sol);
[test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing_patch.sol](test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_nftPermanentlyLocks` (control, original code) | PASS: NFT ID 5 is owned by the bridge after the failed return attempt |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DecimalsAreUnknown(nft)`; no L2 unit credited; a user bridging NFT ID 5 directly gets the same revert and keeps the NFT |
| `test_patched_erc20StillBridges` (functionality) | PASS: an 18-decimal and a 6-decimal ERC20 bridge normally (100e18 and 50e6 move into the bridge, recipient credited) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `DecimalsAreUnknown` revert
that rolls the NFT transfer back.

## Sources
- [AuditVault finding #33298](https://github.com/Auditware/AuditVault/blob/main/findings/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing.md)
- [Linea fix `35c7807`](https://github.com/Consensys/zkevm-monorepo/commit/35c7807756ccac2756be7da472f5e6ce0fd9b16a)
