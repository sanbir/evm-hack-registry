# IntentX: claim() reads pending rewards for the zero address, then wipes the caller's real balance unpaid

> **Vulnerability classes:** vuln/reward-accounting · vuln/uninitialized-read · vuln/reward-loss
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-intent.md -->

## Root cause

claim() reads `_amountOut = pendingRewards[_owner]` (line 89) while `_owner` is still the zero address (== 0), accumulates only the per-token rewards, then sets `_owner` to the caller (line 92) and wipes `pendingRewards[_owner] = 0` (line 93). The caller's real accrued pending balance is never included in the payout total and is zeroed — the staker permanently loses their rewards.

```solidity
    function claim(uint256 _tokenId) external returns (uint256) {
        address _owner;
        uint256 _amountOut = pendingRewards[_owner]; // @> reads pendingRewards[address(0)] == 0, not the caller's balance
        // add up the rewards of the xINTX token to the (wrongly-zero) pending total
```

## Why it's exploitable here

- `_amountOut = pendingRewards[_owner]` executes before `_owner` is resolved to the caller (it reads `pendingRewards[address(0)] == 0`).
- The payout total therefore never includes the caller's accrued rewards.
- `pendingRewards[_owner] = 0` then wipes the caller's real balance, so the rewards can never be claimed again.

## Attack path

```mermaid
flowchart TD
  A["Staker accrues 1,000 pending rewards"] --> B["claim() reads pendingRewards[address(0)] == 0"]
  B --> C["_owner set to caller only after the read"]
  C --> D["Payout total omits the caller's pending"]
  D --> E["pendingRewards[caller] wiped to 0"]
  E --> F["Staker permanently loses 1,000 rewards"]
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `StakedINTX`:

1. **Line 84** — _ownerOf(_tokenId) returns msg.sender — but only used AFTER the pending balance was already read for address(0).
2. **Line 91** — **VULN.** _amountOut accumulates only tokenRewards; the caller's pendingRewards (read as 0 on line 89 for address(0)) is never included.
3. **Line 94** — rewardToken.transfer pays _amountOut, and the caller's real pending balance was wiped to 0 (line 93) — permanently lost.

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-variant control):

```bash
cd 59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte_exp
forge test -vv
```

Expected: both tests PASS — the exploit test asserts the caller receives 0 while 1,000 was accrued and wiped; the fixed order pays the caller their full pending balance. The browser EVM Playground is served at `/hacks/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte/`.

## Remediation

Resolve `_owner` to the caller BEFORE reading `pendingRewards`, include that balance in the payout, then zero it.

## Fix

**Read, zero and pay the caller's own pendingRewards in claim().** `claim()` now uses
`pendingRewards[msg.sender]` on the three lines that used `_owner`: the initial read (where `_owner`
was still `address(0)`), the reset to 0 and the payout. The caller's accrued balance is added to
`_amountOut` before it is zeroed. Storage layout, interface and line numbers are unchanged, and the
`StakedINTXFixed` control contract is untouched. The `Exploit` runs the same calls; only its loss
measure becomes `pendingBefore - pendingAfter - received`, which still gives 1,000 on the vulnerable
code (where `received` is 0). This is the fix IntentX shipped
([intentx-SmartContracts commit 31182ab](https://github.com/Intent-X/intentx-SmartContracts/commit/31182abb586743450bcfb4359b26b5eee34b7f4d)).

```diff
     function claim(uint256 _tokenId) external returns (uint256) {
         address _owner;
-        uint256 _amountOut = pendingRewards[_owner]; // @> reads pendingRewards[address(0)] == 0, not the caller's balance
-        // add up the rewards of the xINTX token to the (wrongly-zero) pending total
+        uint256 _amountOut = pendingRewards[msg.sender]; // FIX: read the caller's own pending balance, not pendingRewards[address(0)]
+        // add up the rewards of the xINTX token to the caller's pending total
         _amountOut += tokenRewards[_tokenId];
-        _owner = _ownerOf(_tokenId); // _owner set to caller only AFTER the read above
-        pendingRewards[_owner] = 0; // caller's real pending balance wiped, never included in _amountOut
-        rewardToken.transfer(_owner, _amountOut);
+        _owner = _ownerOf(_tokenId); // no longer used for the pending balance (read, zeroed and paid as msg.sender)
+        pendingRewards[msg.sender] = 0; // FIX: zero the same balance that was just added to _amountOut
+        rewardToken.transfer(msg.sender, _amountOut); // FIX: pay the caller whose balance was read
         return _amountOut;
     }
```

In the `Exploit`'s `run()`:

```diff
-        // Pending went from PENDING -> 0 but nothing was transferred: pure loss.
-        lost = pendingBefore - pendingAfter;
+        // Loss = pending zeroed minus what was actually paid out (0 if the claim paid it).
+        lost = pendingBefore - pendingAfter - received;
```

**Why it stops the exploit.** The loss came from `_amountOut` starting at
`pendingRewards[address(0)] = 0` while the later reset zeroed the caller's real 1,000. With the fix
`_amountOut` starts at the caller's 1,000 (plus 0 per-token rewards for token 7), the balance is
zeroed only after it was counted, and `rewardToken.transfer` pays the staker the full 1,000 INTX.
The staking contract is left with 0 instead of 1,000 stranded tokens, and `run()` mints 0
LOST-REWARDS (1,000 − 0 − 1,000).

**Provenance.** Quantstamp recommended setting `_owner` to the caller's address. IntentX marked the
finding Fixed in commit `31182ab` ("Now, _msgSender is used for pendingRewards[]"), which changes
the same three lines of the real `claim(uint[] _tokenIds)`: the read and the reset of
`pendingRewards` and the `rewardToken.transfer` recipient all become `_msgSender()`. The PoC's
minimal double has no `_msgSender()`, so the patch uses `msg.sender`; the real contract's
per-token loop and its `Claim` event (which still logs `_owner`) are not modelled.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte.sol](patch/src/test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte.sol);
[test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte_patch.sol](test/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-inte_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pending_rewards_wiped_without_payout` (control, original code) | PASS: 1,000 pending wiped, 0 received, 1,000 stranded in the staking contract |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: pending 1,000 → 0, staker receives 1,000, staking contract holds 0, `lost` = 0 |
| `test_patched_claimPaysPendingPlusTokenRewards` (pending + per-token rewards) | PASS: first claim pays 1,250 (1,000 pending + 250 token rewards); a second claim pays only 250 |
| `test_patched_claimLeavesOtherStakersPending` (two stakers) | PASS: alice's claim pays her 1,000 and leaves bob's 2,000 untouched; bob then receives his 2,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `StakedINTX`. "Go to the fix" stops on line 89, where `_amountOut`
now starts at the caller's 1,000. The LOST-REWARDS marker reads 1,000 in Vulnerable mode and 0 in
Patched mode, where the staker's `received` is 1,000.

## References

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59427-user-pending-rewards-can-never-be-paid-out-quantstamp-intent.md
