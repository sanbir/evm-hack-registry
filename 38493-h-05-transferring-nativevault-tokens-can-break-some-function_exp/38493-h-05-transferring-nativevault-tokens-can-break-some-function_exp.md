# Karak slash charges a node owner for shares that were already transferred

> **Vulnerability classes:** vuln/logic/share-slash · vuln/arithmetic/restaked-balance

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/38493-h-05-transferring-nativevault-tokens-can-break-some-function.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 ETH of share backing is slashed. The buyer still holds 100 shares and those shares convert to 0 |
| **Vulnerable contract** | `NativeVault.slash` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Slash uses totalRestakedETH minus convertToAssets of the owner's remaining balance |

```mermaid
flowchart TD
    A["Owner deposits 100 ETH and receives 100 shares"] --> B["Owner transfers the 100 shares"]
    B --> C["totalRestakedETH is still 100 and balanceOf owner is 0"]
    C --> D["VULN slash computes 100 minus 0"]
    D --> E["Vault pays out 100 ETH and the buyer's shares convert to 0"]
    A --> F["Control slashes while the owner still holds the shares"]
    F --> G["100 minus 100 is 0 and the 100 ETH stays"]
```

## TL;DR

`slash` computes `totalRestakedETH[owner] - convertToAssets(balanceOf(owner))`. A share transfer changes `balanceOf` and does not change `totalRestakedETH`.

The owner deposits 100 ETH and receives 100 shares, then transfers them. `balanceOf` is 0, so the slash is 100 ETH. The vault pays that 100 out. The buyer still has 100 shares, and `convertToAssets` of those shares is 0.

Calling `slash` while the owner still holds the 100 shares computes 100 - 100 = 0. The vault keeps the 100 ETH.

## The vulnerable code

```solidity
uint256 held = balanceOf[nodeOwner];
uint256 backed = convertToAssets(held);
uint256 restaked = totalRestakedETH[nodeOwner];
slashedAssets = restaked - backed; // @> VULN: a transferred balance slashes the ETH that backs the recipient's shares
totalAssets -= slashedAssets;
```

The quoted line is `node.totalRestakedETH - convertToAssets(balanceOf(nodeOwner))`.

## Impact

100 ETH that backs the transferred shares is slashed. The recipient keeps the shares and the shares are worth 0.

## Fix

**Disallow transfers of NativeVault shares.** The vault's share transfer, `transferShares`, now
reverts with `NotImplemented()`. This is the fix Karak shipped: its `NativeVault` overrides
`transfer` and `transferFrom` with `revert NotImplemented()`
([NativeVault.sol in the Code4rena 2024-07 scope](https://github.com/code-423n4/2024-07-karak/blob/main/src/NativeVault.sol#L536-L551)).
The slash formula, `deposit`, the storage layout and the other functions are unchanged. The error
is declared at the end of the file so no line moves.

```diff
-    function transferShares(address to, uint256 shares) external {
-        balanceOf[msg.sender] -= shares;
-        balanceOf[to] += shares;
+    function transferShares(address to, uint256 shares) external pure {
+        to = to; shares = shares; // to suppress warnings, as in Karak's override
+        revert NotImplemented(); // FIX: shares stay with the node owner whose totalRestakedETH backs them
     }
```

```diff
+
+// FIX: Karak's NativeVault reverts share transfers with this error.
+error NotImplemented();
```

**Why it stops the exploit.** The over-slash needs `balanceOf(owner)` to fall while
`totalRestakedETH[owner]` stays at 100 ETH. The only way to make that happen was the share
transfer, which now reverts. The exploit's `transferShares(buyer, 100 ETH)` call fails with
`NotImplemented()` and `run()` reverts with it: no slash runs, 0 ETH is charged, 0 MIS-SLASH is
minted and the caller keeps its 100 ETH. Done by hand, the owner keeps all 100 shares and the
slash computes 100 - 100 = 0, so the vault keeps its 100 ETH backing.

**Provenance.** Pashov's June review (H-05) recommended overriding `transfer` and `transferFrom`
to disallow transfers of the token. Karak's later `NativeVault` does exactly that. This PoC's
model has a single transfer function, `transferShares`, so the patch makes that one revert the
same way.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/38493-h-05-transferring-nativevault-tokens-can-break-some-function.sol](patch/src/test/38493-h-05-transferring-nativevault-tokens-can-break-some-function.sol);
[test/38493-h-05-transferring-nativevault-tokens-can-break-some-function_patch.sol](test/38493-h-05-transferring-nativevault-tokens-can-break-some-function_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transfer_then_slash_takes_the_backing` (control, original code) | PASS: slash charges 100 ETH, vault balance 0, the buyer's 100 shares convert to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotImplemented()`, the 100 ETH never leaves; by hand the transfer reverts, the owner keeps 100 shares, slash charges 0, vault keeps 100 ETH |
| `test_patched_depositAndSlashStillWork` (functionality) | PASS: two owners deposit 100 and 60 ETH, shares mint 1:1, both slashes charge 0, the shares are still worth 100 and 60 ETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on `transferShares`, which now reverts
before any share moves.
