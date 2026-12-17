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

**Deposit claims only through the relay created with the bridge.** `_bridgeFunds` no longer
calls `RelayTxData.to` with `RelayTxData.data`. It approves the immutable `relayDepository` the
constructor creates and calls `depositErc20` for the claimed amount. Solver transfers are no
longer a user-supplied call. `claimWinnings` and the `RelayTxData` struct stay, so the same
attack payload still compiles; `to` and `data` are ignored. The relay address is appended as an
immutable.

```diff
     constructor(MockUSDC _usdc, JackpotTicketNFT _nft) {
         usdc = _usdc;
         jackpotTicketNFT = _nft;
+        relayDepository = address(new RelayDepository(_usdc));
     }
```

```diff
-    function _bridgeFunds(RelayTxData memory _bridgeDetails, uint256 _claimedAmount) private {
-        if (_bridgeDetails.approveTo != address(0)) {
-            usdc.approve(_bridgeDetails.approveTo, _claimedAmount);
-        }
-        (bool success,) = _bridgeDetails.to.call(_bridgeDetails.data);
+    function _bridgeFunds(RelayTxData memory, uint256 _claimedAmount) private {
+        usdc.approve(relayDepository, _claimedAmount);
+        (bool success,) = relayDepository.call(
+            abi.encodeWithSignature("depositErc20(uint256)", _claimedAmount)
+        );
```

**Why it stops the exploit.** The same `Exploit.run()` still builds `to = JackpotTicketNFT` and
`data = safeTransferFrom(bridge, Thief, 42)`. The bridge never makes that call. Ticket 42 stays
in custody, so `run()` reverts with `harm: NFT not stolen`. Replayed with custody already in
place, a helper target whose calldata is `safeTransferFrom(bridge, thief, 42)` also fails to
move the ticket: the attacker's own 100 USDC goes to the relay, the victim's winnings stay
100 USDC, and the Thief holds no NFT and 0 USDC. A claim whose `to` is USDC and whose calldata
is `transfer` to the thief does the same. A winner's 250 USDC claim still lands on the relay
when the supplied calldata is a transfer to the winner. The vulnerable run moves ticket 42 to
the Thief and pulls the 100 USDC.

**Provenance.** Megapot's released
[JackpotBridgeManager.sol @ 94a4ee9](https://github.com/coordinationlabs/megapot-v2-public/blob/94a4ee93bd3466707f9c98594e2f6ba586283349/contracts/JackpotBridgeManager.sol)
removed the arbitrary call: `RelayTxData` became `{bridgeId, amount}` and `_bridgeFunds` approves
and calls only the immutable `relayDepository` via `depositErc20`. This reduction keeps the old
struct so the same `Exploit` still builds the NFT payload, and it creates the relay in the
constructor because this model has no separate deployment step. Code4rena's H-01 note, which
asks to validate `RelayTxData` or whitelist targets, is the weaker alternative the previous
patch used.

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
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `harm: NFT not stolen`. A helper target whose calldata is `safeTransferFrom(bridge, thief, 42)` leaves ticket 42 with the bridge, the victim's 100 USDC claimable, the Thief at 0 USDC, and the attacker's 100 USDC on the relay |
| `test_patched_custodyNftStaysWithBridge` | PASS: a claim with `to` = USDC and `transfer` calldata to the thief leaves ticket 42 with the bridge; the 100 USDC goes to the relay |
| `test_patched_honestClaimBridgesFunds` | PASS: a winner's 250 USDC claim lands on the bridge's relay even though the supplied calldata is a transfer to the winner; the other ticket and its 100 USDC stay |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `depositErc20` call, which
replaces the user-supplied call.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64140-h-01-attacker-can-steal-jackpotticketnfts-from-jackpotbridge.md)
- Report: https://code4rena.com/reports/2025-11-megapot
- Reduced source provenance: github.com/code-423n4/2025-11-megapot@f0a7297 JackpotBridgeManager.sol
