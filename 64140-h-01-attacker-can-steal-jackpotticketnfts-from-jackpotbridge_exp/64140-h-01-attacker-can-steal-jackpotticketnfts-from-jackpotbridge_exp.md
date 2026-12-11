# Megapot — Attacker can steal JackpotTicketNFTs from JackpotBridgeManager

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.md -->
<!-- date: 2025-11 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/bridge · sector/nft · genome: broken-logic · direct-drain · account-ownership

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker steals custody JackpotTicketNFTs (and drains approved USDC via callback) |
| **Protocol** | Megapot |
| **Bug class** | User-controlled external call in `_bridgeFunds` after USDC approve |
| **Finding** | Code4rena 2025-11-megapot H-01 · #64140 |
| **Report** | https://code4rena.com/reports/2025-11-megapot |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`_bridgeFunds` calls `_bridgeDetails.to` with attacker-supplied calldata after optionally approving USDC. Pointing `to` at the ticket NFT and `data` at `safeTransferFrom(bridge → thief, victimId)` steals custody NFTs; `onERC721Received` pulls the approved USDC so the balance check passes.

**HARM:** victim's ticket NFT moves to the attacker contract; bridge USDC for the claim is drained in the callback.

---

## Root cause

User-controlled low-level call in `_bridgeFunds` with no whitelist / RelayTxData validation.

## Preconditions

Bridge holds victim ticket NFTs in custody; attacker has claimable winnings.

## Attack walkthrough

See synthetic `test/64140-….sol`. Story beats: seed custody → malicious `claimWinnings` → `_bridgeFunds` external call → NFT stolen.

## Diagrams

```mermaid
flowchart TD
    A["Attacker claimWinnings"] --> B["_bridgeFunds"]
    B --> C["approve USDC to thief"]
    B --> D["call NFT.safeTransferFrom"]
    D --> E["onERC721Received pulls USDC"]
    E --> F["balance check passes"]
    D --> G["Victim NFT now at thief"]
```

## Impact

Custody NFTs representing cross-chain tickets/winnings can be stolen by any claimer who supplies a malicious `RelayTxData`.

## Fix

**Reject relay calls that target the ticket NFT or USDC.** `_bridgeFunds` now validates
`RelayTxData` before it approves or calls anything: if `to` is the JackpotTicketNFT contract or
USDC, the two contracts on which the bridge's own address holds the custody tickets and the funds,
it reverts with a new `InvalidBridgeTarget` error. Nothing else changes: same storage, same
`claimWinnings` interface and `RelayTxData` struct, same post-call balance check.

```diff
     error NotTicketOwner();
+    error InvalidBridgeTarget();
```

```diff
     function _bridgeFunds(RelayTxData memory _bridgeDetails, uint256 _claimedAmount) private {
+        // Validate RelayTxData: the relay call may not use the bridge's authority over custody NFTs or USDC.
+        if (_bridgeDetails.to == address(jackpotTicketNFT) || _bridgeDetails.to == address(usdc)) revert InvalidBridgeTarget();
         // Approval address is determined off-chain based on whether depository or approvalProxy is being used
         // If the route requires a direct transfer to a solver the approval address will be 0 and we will
         // skip approval.
```

```diff
         if (preUSDCBalance - postUSDCBalance != _claimedAmount) revert NotAllFundsBridged();
-        // FIX: whitelist _bridgeDetails.to / validate RelayTxData before the call
 
         emit FundsBridged(_bridgeDetails.to, _claimedAmount);
     }
```

**Why it stops the exploit.** The relay call runs with the bridge as `msg.sender`, and in
Megapot's ERC721 the bridge, as owner of every custody ticket, may move them: `to = JackpotTicketNFT`
with `data = safeTransferFrom(bridge, Thief, 42)` moves the victim's ticket. With the fix, `_bridgeFunds`
sees `to == address(jackpotTicketNFT)` and reverts with `InvalidBridgeTarget` before approving USDC
to the Thief and before the call. The revert unwinds the whole claim: ticket 42 stays with the
bridge, the victim's 100 USDC of winnings stay claimable, and the Thief ends with no NFT and
0 USDC (vulnerable run: ticket 42 moves to the Thief).

**Provenance.** Code4rena's recommendation for H-01 is to validate `RelayTxData` before the
external call or to call only whitelisted addresses; the
[report](https://code4rena.com/reports/2025-11-megapot) links no sponsor fix. Megapot's released
code ([megapot-v2-public, `JackpotBridgeManager.sol`](https://github.com/coordinationlabs/megapot-v2-public/blob/94a4ee93bd3466707f9c98594e2f6ba586283349/contracts/JackpotBridgeManager.sol))
went further and removed the arbitrary call: `RelayTxData` became `{bridgeId, amount}` and
`_bridgeFunds` approves and calls only the immutable `relayDepository` (`depositErc20`). That
needs a new constructor argument and a different struct, which this PoC's `Exploit` (it deploys
the bridge and builds the old `RelayTxData`) cannot use without being rewritten, so the patch
applies the recommendation's validation branch in place. An owner-managed whitelist would not hold
in this reduction, because the `Exploit` deploys the bridge and would own it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.sol](patch/src/test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.sol);
[test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_patch.sol](test/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: victim ticket 42 moves from bridge custody to the Thief; the Thief's callback pulls the 100 USDC claim so the balance check passes |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidBridgeTarget`; the Thief has no NFT and 0 USDC, the bridge 0 USDC |
| `test_patched_custodyNftStaysWithBridge` | PASS: the same claim with `to` = the NFT, and a variant with `to` = USDC, both revert; ticket 42 stays with the bridge, its owner record and 100 USDC winnings are untouched |
| `test_patched_honestClaimBridgesFunds` | PASS: a winner's claim through a relay-depository stand-in bridges exactly 250 USDC; another user's ticket and winnings are unaffected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the new check in `_bridgeFunds`,
where the relay target (the ticket NFT) is rejected.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.md)
- Report: https://code4rena.com/reports/2025-11-megapot
- Reduced source provenance: github.com/code-423n4/2025-11-megapot@f0a7297 JackpotBridgeManager.sol
