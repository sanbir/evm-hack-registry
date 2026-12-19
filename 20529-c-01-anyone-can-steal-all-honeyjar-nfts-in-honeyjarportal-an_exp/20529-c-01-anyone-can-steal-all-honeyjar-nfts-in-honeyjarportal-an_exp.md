# Bearcave HoneyJarPortal — anyone can pull jars the portal is approved for

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.md -->
<!-- date: 2023-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Bearcave HoneyJarPortal |
| **Finding** | Pashov BearCave C-01, AuditVault 20529 |
| **Vulnerable code** | `HoneyJarPortal._debitFrom` |
| **Harm** | Attacker becomes owner of HoneyJar #1 and takes its 1000 USDC backing |
| **Chain** | local synthetic |

## TL;DR

`sendFrom` is public. `_debitFrom` transfers the jar from `_from` to the portal and does not check that `msg.sender` owns it. `safeTransferFrom` only checks that the portal is the owner or an approved operator. A collector who approved the portal loses jar #1 to any caller, who passes their own address as `_toAddress`. The attacker then `claim`s the 1,000 USDC backing that jar. The control requires `ownerOf(tokenId) == msg.sender`. The attacker's call reverts and the collector's own `sendFrom` still succeeds.

## The vulnerable code

```solidity
function _debitFrom(address _from, uint16, bytes memory, uint256 _tokenId) internal virtual {
    // @> VULN: safeTransferFrom checks the portal's approval, not that msg.sender owns the jar
    honeyJar.safeTransferFrom(_from, address(this), _tokenId);
}
```

`sendFrom` then delivers the locked jar to the address encoded in `_toAddress`. The comment on the original line says the transfer performs the owner and approval checks. Those checks are against the portal, which is `msg.sender` on the NFT, not against the account that called `sendFrom`.

The control adds the check from the recommendation before the transfer:

```solidity
require(honeyJar.ownerOf(_tokenId) == msg.sender, "not owner");
```

## Root cause

The debit trusts `_from` and the portal's allowance. It never asks whether the caller is the owner. Approving the portal for bridging therefore lets every other account spend that approval, including for jars the portal itself holds.

## Preconditions

The collector owns HoneyJar #1. The jar contract holds 1,000 USDC as that token's backing, paid by `claim` to the current owner. The collector has called `setApprovalForAll` for the portal. No other role is required.

## Attack walkthrough

1. Mint jar #1 to the collector. Backing is 1,000 USDC held by the jar contract. `ownerOf(1)` is the collector.
2. The collector approves the portal.
3. The attacker calls `sendFrom(collector, 1, attacker, 1)`.
4. `_debitFrom` pulls the jar from the collector to the portal using the operator approval. `sendFrom` then transfers it to the attacker. `ownerOf(1)` is the attacker.
5. `claim(1)` pays the attacker 1,000 USDC. The jar contract's balance is 0. See [output.txt](output.txt).

The control deploys a portal with the owner check and a fresh jar, still approved for that portal. The attacker's `sendFrom` returns false, `ownerOf` stays the collector, and the 1,000 USDC stays in the jar. The collector then calls `sendFrom` itself and the call succeeds.

## Diagrams

```mermaid
flowchart TD
    A["Collector owns jar 1 and approved the portal"] --> B["Attacker calls sendFrom with _from = collector"]
    B --> C["_debitFrom does not check msg.sender"]
    C --> D["safeTransferFrom accepts the portal approval"]
    D --> E["Portal delivers jar 1 to the attacker"]
    E --> F["ownerOf 1 is the attacker"]
    F --> G["claim pays the attacker 1000 USDC"]
```

## Impact

The collector loses HoneyJar #1. The attacker is the new owner and withdraws the 1,000 USDC that backed it. The same call works for every other jar the portal is approved to move, and for jars the portal itself holds, because a self-transfer by the portal also passes `safeTransferFrom`. With the owner check, the attacker's call does not move the jar and does not pay the attacker. The owner can still bridge their own jar.

## Remediation

In `_debitFrom`, require `honeyJar.ownerOf(_tokenId) == msg.sender` before `safeTransferFrom`. That is the check in the report. The control above uses it: the attacker is rejected, the backing stays put, and the owner's own `sendFrom` still completes.

## Fix

**Require the caller to own the jar before the portal pulls it.** `_debitFrom` now requires `honeyJar.ownerOf(_tokenId) == msg.sender` before `safeTransferFrom`. Storage layout and the external interface stay as they are. This is the owner check HoneyJar shipped in [`HoneyJarPortal`](https://github.com/0xHoneyJar/honeyjar-contracts-v2/blob/89186ce4a7b83a668a0881de8ad6531195275741/src/HoneyJarPortal.sol#L132-L136): `if (honeyJar.ownerOf(_tokenId) != _msgSender()) revert OwnerNotCaller()`.

```diff
     function _debitFrom(address _from, uint16, bytes memory, uint256 _tokenId) internal virtual {
-        // @> VULN: safeTransferFrom checks the portal's approval, not that msg.sender owns the jar
+        require(honeyJar.ownerOf(_tokenId) == msg.sender, "not owner"); // FIX: only the owner may pull the jar
         honeyJar.safeTransferFrom(_from, address(this), _tokenId);
     }
```

**Why it stops the exploit.** The attacker calls `sendFrom` with `_from` set to the collector. The portal is an approved operator, so `safeTransferFrom` would move jar #1. The new require compares `msg.sender` (the attacker) with `ownerOf(1)` (the collector) and reverts with `not owner`. `run()` reverts with that reason, the mint rolls back, and the attacker's USDC balance stays 0. The same `sendFrom` after a mint leaves jar #1 with the collector and 1000000000000000000000 wei (1000 USDC) in the jar contract.

**Provenance.** Pashov C-01 recommends checking that the owner of the token is `msg.sender` ([BearCave review](https://github.com/pashov/audits/blob/e615d8a5319647f95e217616d21770b3d8372f50/solo/md/BearCave-security-review.md)). The shipped `HoneyJarPortal._debitFrom` makes that check with `_msgSender()` and `OwnerNotCaller`, then burns. This PoC quotes the audited body, which locks the jar with `safeTransferFrom` and delivers it in the same `sendFrom`, and the file has no `Context._msgSender`. The patch writes the check as `require(ownerOf == msg.sender, "not owner")`, the predicate the protocol shipped and the string this PoC's control already uses, and keeps `safeTransferFrom` so the owner's send still hands the jar to the recipient. `HoneyJarPortalFixed` is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.sol](patch/src/test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.sol). [test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an_patch.sol](test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an_patch.sol) runs the same `Exploit` against it.

```bash
cd 20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_anyone_pulls_approved_jar_and_takes_backing` (control, original code) | PASS: attacker received jar #1 and 1000000000000000000000 wei; jar USDC balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not owner`; the same `sendFrom` leaves the collector as `ownerOf(1)` and 1000000000000000000000 wei in the jar |
| `test_patched_ownerCanSendOwnJar` (owner send) | PASS: the owner's `sendFrom` delivers jar #1 to the recipient; 1000000000000000000000 wei stays in the jar |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed portal. "Go to the fix" stops on the `require` in `_debitFrom` that reverts with `not owner`.

## How to reproduce

```bash
cd 20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-03-01-BearCave.md
- Synthetic: [test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.sol](test/20529-c-01-anyone-can-steal-all-honeyjar-nfts-in-honeyjarportal-an.sol)
