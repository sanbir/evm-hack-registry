# Bearcave — anyone can burn a HoneyJar, and ownerOf becomes 0

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_exp.sol](test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.md -->
<!-- date: 2023-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — jar 7 is burned, **ownerOf is 0**, **1,000 USDC** cannot be claimed |
| **Protocol** | Bearcave `HoneyJarPortal` |
| **Vulnerable code** | `_debitFrom` burns after `if (_from != _msgSender())` |
| **Bug class** | The caller check does not read `ownerOf` |
| **Finding** | Pashov Audit Group — BearCave, 1 June 2023 · C-02 · id 20610 |
| **Report** | [2023-06-01-BearCave](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-06-01-BearCave.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.md) |
| **Status** | A burn path. Not the March 2023 `safeTransferFrom` steal. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

June 2023 `_debitFrom` does not pull the NFT the way the March finding does. It checks `_from != _msgSender()` and then burns the token id. The attacker sets `_from` to themselves and passes the victim's id.

`ownerOf(7)` goes from the victim to **address(0)**. The **1,000 USDC** backing that jar stays in the NFT contract, and `claim` reverts because nobody owns it.

The March PoC moved the jar to the attacker with `safeTransferFrom`. This one destroys it.

## The vulnerable code

```solidity
function _debitFrom(address _from, uint16, bytes memory, uint256 _tokenId) internal virtual {
    if (_from != _msgSender()) revert OwnerNotCaller();
    // @> VULN: burn ignores ownerOf; any caller who sets _from to themselves destroys the jar
    honeyJar.burn(_tokenId);
}
```

`sendFrom` is public and calls `_debitFrom` with the caller's arguments.

## Root cause

The check compares two arguments the caller controls. It never asks `ownerOf(_tokenId)`. `_from` is not used again. The burn does not care who held the jar.

## Preconditions

- Jar 7 is owned by the victim.
- The jar is backed by 1,000 USDC sitting on the NFT contract.
- The attacker is not the owner and has no approval.

## Attack walkthrough

1. Mint jar 7 to the victim and fund 1,000 USDC of backing.
2. The attacker calls `sendFrom(attacker, ..., 7)`.
3. `_from == msg.sender`, so `OwnerNotCaller` does not fire.
4. `burn` sets `ownerOf` to 0.
5. `claim` reverts. The 1,000 USDC is still on the NFT contract.

Control: the portal requires `ownerOf(tokenId) == msg.sender` before the burn. The same `sendFrom` reverts and the victim still owns jar 7.

## Diagrams

```mermaid
flowchart TD
  A["Victim owns jar 7"] --> B["Attacker calls sendFrom with their own address"]
  B --> C["_from equals the caller"]
  C --> D["burn clears ownerOf"]
  D --> E["ownerOf is 0"]
  E --> F["claim reverts and 1000 USDC stays"]
```

## Impact

The victim loses the NFT. **ownerOf is 0**. **1,000 USDC** of backing can no longer be claimed by anyone. Any other jar id can be burned the same way.

## Remediation

Before burning, require `honeyJar.ownerOf(_tokenId) == msg.sender`.

## Fix

**Require the caller to own the jar before burning it.** `_debitFrom` now reverts with `OwnerNotCaller` unless `honeyJar.ownerOf(_tokenId)` is the caller, then burns. Storage layout and the external interface stay as they are. This is the check HoneyJar shipped in [`HoneyJarPortal`](https://github.com/0xHoneyJar/honeyjar-contracts-v2/blob/89186ce4a7b83a668a0881de8ad6531195275741/src/HoneyJarPortal.sol#L132-L136).

```diff
-    // Quoted check. _from is not used to identify the owner. The jar is burned.
+    // Only the jar's owner may burn it.
     function _debitFrom(address _from, uint16, bytes memory, uint256 _tokenId) internal virtual {
-        if (_from != _msgSender()) revert OwnerNotCaller();
-        // @> VULN: burn ignores ownerOf; any caller who sets _from to themselves destroys the jar
+        if (honeyJar.ownerOf(_tokenId) != _msgSender()) revert OwnerNotCaller();
+
         honeyJar.burn(_tokenId);
     }
```

**Why it stops the exploit.** The attacker calls `sendFrom` with `_from` set to themselves and token id 7. The old check compared `_from` with `msg.sender` and passed. The new check reads `ownerOf(7)`, which is the victim, and reverts with `OwnerNotCaller` before `burn`. `run()` reverts with that error. The same `sendFrom` after a mint leaves the victim as `ownerOf(7)`, with 1000000000000000000000 wei (1000 USDC) still on the jar, and the victim's `claim` succeeds.

**Provenance.** Pashov C-02 says the `_from != _msgSender()` check does not read the owner, and that the caller must own the NFT about to be burned ([BearCave second review](https://github.com/pashov/audits/blob/e615d8a5319647f95e217616d21770b3d8372f50/solo/md/BearCave-second-security-review.md#L115)). HoneyJar shipped `if (honeyJar.ownerOf(_tokenId) != _msgSender()) revert OwnerNotCaller();` then `honeyJar.burn` ([HoneyJarPortal.sol](https://github.com/0xHoneyJar/honeyjar-contracts-v2/blob/89186ce4a7b83a668a0881de8ad6531195275741/src/HoneyJarPortal.sol#L132-L136)). This PoC already has `_msgSender`, `OwnerNotCaller`, and `burn`, so the patch is that check and drops the redundant `_from` comparison. `HoneyJarPortalFixed` is unchanged. The Solodit report URL in Sources returns 404; the review above is the June 2023 report.

**Verified with Foundry.** The patched copy is [patch/src/test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.sol](patch/src/test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.sol). [test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_patch.sol](test/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_patch.sol) runs the same `Exploit` against it.

```bash
cd 20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_anyone_burns_the_jar` (control, original code) | PASS: `ownerOf(7)` became 0; 1000000000000000000000 wei stuck; `claim` reverted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OwnerNotCaller`; the same `sendFrom` leaves `ownerOf(7)` as `0x000000000000000000000000000000000000bEEF` and 1000000000000000000000 wei on the jar; the victim's `claim` succeeds |
| `test_patched_ownerCanBridgeOwnJar` (owner bridge) | PASS: the owner's `sendFrom` burns jar 7 (`ownerOf` 0); jar 8 stays with `0x000000000000000000000000000000000000cafE`; 1000000000000000000000 wei stays on the jar; that holder still claims |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed portal. "Go to the fix" stops on the `ownerOf` check in `_debitFrom` that reverts with `OwnerNotCaller`.

## Sources

- [AuditVault finding 20610](https://github.com/Auditware/AuditVault/blob/main/findings/20610-c-02-anyone-can-burn-any-nft-in-the-honeyjarportal-pashov-no.md)
- [Pashov BearCave review, 1 June 2023](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-06-01-BearCave.md)
- The quoted `OwnerNotCaller` check is from that report. This is not finding 20529, whose `_debitFrom` is `safeTransferFrom`.

### Taxonomy

- `vuln/access-control/missing-check` · `vuln/logic/missing-check`
