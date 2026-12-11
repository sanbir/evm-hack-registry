# Stake.Link reSDL bridge — stale approval steals returned lock
<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc.md -->
<!-- date: 2023-12 -->
> **Vulnerability classes:** vuln/access-control/missing-check · vuln/bridge/missing-validation
## Key info
| Field | Value |
|---|---|
| Loss | Bridged reSDL lock is stolen from its recipient |
| Chain | Local synthetic |
## TL;DR
`handleOutgoingRESDL` removes the lock owner but does not delete its transfer approval. When the same ID returns to a victim, the stale approved account transfers the lock away.
## The vulnerable code
```solidity
delete ownerOf[id]; /* FIX: delete tokenApprovals[id]; */ // @> VULN: bridge departure deletes owner but preserves stale transfer approval.
```
## Attack walkthrough
The seller pre-approves an alternate account, bridges the lock to a victim, and the alternate account calls `transferFrom` after the lock returns. The local PoC asserts that the attacker is final owner.
## Diagrams
```mermaid
sequenceDiagram
    participant S as Seller
    participant B as Bridge pool
    participant V as Victim
    S->>B: set stale approval and bridge lock
    B-->>V: return same lock ID
    S->>B: approved alternate transfers lock
```
## Remediation
Delete `tokenApprovals[lockId]` when outgoing bridging burns or removes lock ownership.
## Fix

**Delete the lock's transfer approval when it is bridged out.** `handleOutgoingRESDL` now
also deletes `tokenApprovals[id]` on the same line where it deletes the lock and its owner.
Nothing else changes: same storage layout, same external interface. This is the fix Stake.link
shipped ([commit dc86d4a](https://github.com/stakedotlink/contracts/commit/dc86d4ae58024d844f875a23eba4a6d393c61b51)),
which adds `delete tokenApprovals[_lockId];` to `handleOutgoingRESDL` in both `SDLPoolPrimary`
and `SDLPoolSecondary`.

```diff
- function handleOutgoingRESDL(address sender,uint id,address) external {require(ownerOf[id]==sender); delete locks[id]; delete ownerOf[id]; /* FIX: delete tokenApprovals[id]; */ } // @> VULN: bridge departure deletes owner but preserves stale transfer approval.
+ function handleOutgoingRESDL(address sender,uint id,address) external {require(ownerOf[id]==sender); delete locks[id]; delete ownerOf[id]; delete tokenApprovals[id]; } // FIX: bridge departure also clears the transfer approval (Stake.link commit dc86d4a).
```

**Why it stops the exploit.** The theft relies on the seller's approval to his alt account
surviving the trip out of the chain and back. With the fix the approval is wiped when lock 2
leaves, so after `handleIncomingRESDL` restores the lock for the victim (`0xBEEF`),
`tokenApprovals(2)` is `address(0)`. The PoC's own check that the approval is still there
reverts with `approval cleared` and the whole run is rolled back. Without that check, the
alt account's `transferFrom` fails its approval `require`, and the victim keeps lock 2 with its
1000 locked.

**Provenance.** The CodeHawks finding recommends deleting `tokenApprovals[_lockId]` in
`handleOutgoingRESDL`; Stake.link shipped exactly that in commit dc86d4a ("bug fixes and
improvements", 2024-02-20), in both pools. The PoC models only the primary pool, so the patch
applies the one-line delete there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc.sol](patch/src/test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc.sol);
[test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc_patch.sol](test/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_staleApprovalStealsReturnedLock` (control, original code) | PASS: the alt account moves the returned lock 2 from the victim to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `approval cleared`; replaying the steps without that check, the alt account's `transferFrom` reverts and the victim keeps lock 2 (1000 locked) |
| `test_patched_approvalAndBridgeRoundTripStillWork` (functionality) | PASS: an approved spender moves a lock that stayed on the chain; a lock bridged out and back is owned by its receiver, who can approve and transfer it again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on `handleOutgoingRESDL`, which now
deletes the approval along with the owner.

## Sources
- [AuditVault finding #29738](https://github.com/Auditware/AuditVault/blob/main/findings/29738-a-user-can-steal-an-already-transfered-and-bridged-resdl-loc.md)
- [Stake.Link audited source](https://github.com/Cyfrin/2023-12-stake-link/blob/main/contracts/core/sdlPool/SDLPoolPrimary.sol)
