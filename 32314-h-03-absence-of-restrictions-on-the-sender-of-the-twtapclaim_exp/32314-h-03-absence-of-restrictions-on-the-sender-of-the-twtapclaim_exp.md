# Tapioca twTAP — anyone can claim an approved position's rewards

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/access-control/missing-owner-check · vuln/logic/missing-check · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Tapioca DAO |
| **Finding** | Code4rena 2024-02 H-03, AuditVault 32314 |
| **Vulnerable code** | `TwTAP.claimRewards` |
| **Harm** | 1,000 TAP taken by the attacker; the victim's later claim returns 0 |
| **Chain** | local synthetic |

## TL;DR

`twTAP.claimRewards` checks that the recipient `_to` owns the position or is approved for it. It never checks `msg.sender`. A destination-chain permit that anyone can deliver approves `TapTokenReceiver`. The attacker then delivers the claim message, names themselves as `sendTo`, and the receiver forwards the position's TAP. The owner's own claim, run after that, returns 0.

## The vulnerable code

```solidity
function claimRewards(uint256 _tokenId, address _to)
    external
    nonReentrant
    whenNotPaused
    returns (uint256[] memory amounts_)
{
    _requireClaimPermission(_to, _tokenId);
    amounts_ = _claimRewards(_tokenId, _to);
}

function _requireClaimPermission(address _to, uint256 _tokenId) internal view {
    // @> VULN: checks `_to`, not msg.sender. Any caller can claim to an approved receiver.
    if (!_isApprovedOrOwner(_to, _tokenId) && !isERC721Approved(_ownerOf(_tokenId), _to, address(this), _tokenId)) {
        revert NotApproved(_tokenId, msg.sender);
    }
}
```

The warden's patch also requires `_requireClaimPermission(msg.sender, _tokenId)`. Tapioca noted that this still lets the receiver through, because in that call `msg.sender == _to`. Restricting the caller to the position owner closes both the direct call and the receiver path.

## Root cause

The permission helper asks whether `_to` is the owner or an approved operator. The cross-chain claim is built so `_to` is `TapTokenReceiver`, which the user is expected to approve. Nothing asks whether the account that triggered the permit, or the account that sent the claim message, is that owner. The receiver then pays `sendTo` from the message, and that field is attacker-controlled.

## Preconditions

The victim holds a twTAP position with accrued TAP. The destination-chain permit that approves `TapTokenReceiver` can be delivered by anyone, not only by the owner. The claim message is not bound to the source-chain sender.

## Attack walkthrough

1. Position 1 is owed 1,000 TAP, escrowed in twTAP. The owner is the victim.
2. The attacker delivers the permit. `getApproved(1)` becomes `TapTokenReceiver`.
3. The attacker calls the claim message with `sendTo` set to themselves.
4. The receiver calls `claimRewards(1, address(this))`. The permission check sees an approved `_to` and does not look at the caller.
5. twTAP transfers 1,000 TAP to the receiver. The receiver forwards it to the attacker.
6. The victim's later claim message runs the same path and gets 0. The victim's TAP balance stays 0.

The control requires `msg.sender` to be the position owner. The attacker's call reverts. The victim's call still pays the 1,000 TAP to the victim.

## Diagrams

```mermaid
flowchart TD
    A["Position 1 is owed 1000 TAP"] --> B["Attacker delivers the public permit"]
    B --> C["TapTokenReceiver is approved for the position"]
    C --> D["Attacker sends the claim message with sendTo set to self"]
    D --> E["VULN: claimRewards checks the recipient, not the caller"]
    E --> F["1000 TAP is paid to TapTokenReceiver"]
    F --> G["Receiver forwards 1000 TAP to the attacker"]
    G --> H["Victim claim now returns 0"]
```

## Impact

The attacker holds the 1,000 TAP that belonged to the victim's position. A later claim, including the owner's own cross-chain claim, returns an empty amount, so nothing is bridged to the victim. The report's front-run variant leaves the same tokens sitting in `TapTokenReceiver` instead of forwarding them; either way the owner is paid 0.

## Remediation

Only the position owner may call `claimRewards`. Checking that the caller is merely approved does not help when the approved address is `TapTokenReceiver` and the attacker is the one who asked it to claim.

## Fix

**Authorize the caller of the reward claim, not the recipient it names.** twTAP's
`claimRewards(tokenId)` drops the caller-chosen `_to`: it checks that `msg.sender` owns or is
approved for the position and pays `msg.sender`. This is the shape of the twTAP Tapioca deployed
(verified source of twTAP on Arbitrum One, `0x492A25874513883197bfa420284BdD881f3Df7Cf`).
`TapTokenReceiver.claimTwpTapRewards` also checks who sent the claim: only the position owner or
an account it approved. Storage layout is unchanged; the only interface change is the removed
`_to` parameter.

```diff
-    function claimRewards(uint256 _tokenId, address _to)
+    function claimRewards(uint256 _tokenId)
         external
         nonReentrant
         whenNotPaused
         returns (uint256[] memory amounts_)
     {
-        _requireClaimPermission(_to, _tokenId);
-        // FIX: also require the caller to be the position owner. An approved receiver is not enough.
-        amounts_ = _claimRewards(_tokenId, _to);
+        _requireClaimPermission(msg.sender, _tokenId); // FIX: the caller must own or be approved for the position
+        // FIX: no `_to` parameter. The rewards go to the authorized caller (Tapioca's shipped twTAP).
+        amounts_ = _claimRewards(_tokenId, msg.sender);
     }
 }
 
 // TapTokenReceiver
     function claimTwpTapRewards(uint256 tokenId, address sendTo) external returns (uint256 claimedAmount) {
-        uint256[] memory amounts = twTap.claimRewards(tokenId, address(this));
+        // FIX: the claim message must come from the position owner or an account it approved.
+        if (msg.sender != twTap.ownerOf(tokenId) && twTap.getApproved(tokenId) != msg.sender) revert TwTAP.NotApproved(tokenId, msg.sender);
+        uint256[] memory amounts = twTap.claimRewards(tokenId);
         claimedAmount = amounts[0];
         if (claimedAmount != 0) reward.transfer(sendTo, claimedAmount);
     }
```

**Why it stops the exploit.** The public permit still approves `TapTokenReceiver`, but that
approval belongs to the receiver, not to the attacker. When the attack contract sends the claim
message, `claimTwpTapRewards` sees a sender that is neither the owner nor approved and reverts
with `NotApproved(1, <attack contract>)`. The whole run unwinds: the attacker gets 0 TAP, twTAP
still holds the 1,000 TAP and position 1 still owes it to the victim. The report's direct
front-run (calling twTAP with the receiver as `_to`) is gone too: `claimRewards` now checks the
caller, and the attacker is not approved.

**Provenance.** The warden's patch (also check `msg.sender`) does not help on the receiver path,
where `msg.sender == _to`, as Tapioca pointed out. Tapioca's deployed twTAP instead authorizes
`msg.sender` and pays `msg.sender`; that change is applied here. On its own it does not stop
this PoC, whose attack goes through the approved receiver, and the deployed `TapTokenReceiver`
does not check the claim's sender either. The receiver check is ours, following the
recommendation of the sponsor-confirmed duplicate
([Code4rena issue #120](https://github.com/code-423n4/2024-02-tapioca-findings/issues/120)):
the source-chain sender must be the owner or approved. In this reduced model that sender is
`msg.sender` of `claimTwpTapRewards`. The Remediation above (only the owner may call
`claimRewards`) would also block the receiver when the owner uses it, so the owner's own
cross-chain claim would fail; the patch keeps that flow working.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim.sol](patch/src/test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim.sol);
[test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim_patch.sol](test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_takes_victim_twtap_rewards` (control, original code) | PASS: attacker holds 1,000 TAP, the victim's later claim returns 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotApproved(1, exploit)`; attacker 0 TAP, twTAP still holds 1,000 TAP, position still owes 1,000 |
| `test_patched_directFrontRunBlocked` (the report's front-run) | PASS: after the public permit, a direct `claimRewards(1)` by the attacker reverts; nothing lands in the receiver |
| `test_patched_ownerClaimThroughReceiverPays` (functionality) | PASS: the owner approves the receiver and sends the claim; 1,000 TAP reaches the owner |
| `test_patched_ownerDirectClaimPays` (functionality) | PASS: the owner claims on twTAP directly and receives 1,000 TAP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contracts. "Go to the fix" stops on the receiver's sender check,
which reverts the attacker's claim message.

## How to reproduce

```bash
cd 32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim.md
- Code4rena report: https://code4rena.com/reports/2024-02-tapioca
- Code4rena issue: https://github.com/code-423n4/2024-02-tapioca-findings/issues/142
- Vulnerable function: https://github.com/Tapioca-DAO/tap-token/blob/20a83b1d2d5577653610a6c3879dff9df4968345/contracts/governance/twTAP.sol#L396-L404
- Receiver call: https://github.com/Tapioca-DAO/tap-token/blob/20a83b1d2d5577653610a6c3879dff9df4968345/contracts/tokens/TapTokenReceiver.sol#L156
