# Amphor AsyncSynthVault — delegated requestRedeem locks the assets

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check · vuln/logic/incorrect-state-transition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Amphor |
| **Finding** | Sherlock 2024-03 H-2, AuditVault 30917 |
| **Vulnerable code** | `AsyncSynthVault._createRedeemRequest` |
| **Harm** | 20 assets locked in the claimable silo; owner and delegate each claim 0 |
| **Chain** | local synthetic |

## TL;DR

`requestRedeem` may be called by a delegate who holds share allowance. The vault credits `redeemRequestBalance[receiver]` and then stores the epoch on `lastRedeemRequestId[owner]`. `claimRedeem` always reads `lastRedeemRequestId[msg.sender]` and that caller's bucket. After `settle()` advances the epoch, the delegate's id is still 0 and the owner's bucket is empty. The 20 assets moved into the claimable silo stay there. Neither party can withdraw them.

## The vulnerable code

```solidity
epochs[epochId].redeemRequestBalance[receiver] += shares;
// FIX: lastRedeemRequestId[receiver] = epochId;
// @> VULN: claimRedeem reads lastRedeemRequestId[msg.sender]; this stores the owner
lastRedeemRequestId[owner] = epochId;
```

This is the audited assignment. The balance is indexed by the receiver, the request id by the owner. `claimRedeem` uses one address, `msg.sender`, for both lookups.

## Root cause

Amphor's async vault allows one open redeem request per user and records which epoch it belongs to in `lastRedeemRequestId`. On claim, the caller is treated as the owner of that request:

```solidity
uint256 lastRequestId = lastRedeemRequestId[owner];
uint256 shares = epochs[lastRequestId].redeemRequestBalance[owner];
```

`owner` here is `msg.sender`, not the `owner` argument of `requestRedeem`. A delegated call therefore writes the index in a slot the claim path never reads, and stores the balance in a slot the owner's claim does not read. `settle()` burns the escrowed shares and moves the underlying into the claimable silo. The silo can only be drawn by a claim that finds a non-zero balance, so the assets are stuck.

## Preconditions

The share owner has deposited and approved a delegate for the shares. The vault is closed, which is when `requestRedeem` is allowed. The delegate calls `requestRedeem(shares, delegate, owner)`. The vault owner then calls `settle()`, which advances `epochId` in the same transaction. No block timestamp change is required.

## Attack walkthrough

1. The share owner deposits 20 assets and receives 20 shares, then approves the delegate for those shares.
2. `close()` shuts the vault. `epochId` is 1.
3. The delegate calls `requestRedeem(20 shares, receiver = delegate, owner = share owner)`.
4. The vault moves the 20 shares into the pending silo, adds 20 to `redeemRequestBalance[delegate]`, and sets `lastRedeemRequestId[share owner] = 1`. The delegate's id stays 0.
5. `settle()` burns the pending shares, transfers 20 assets to the claimable silo, and sets `epochId` to 2.
6. The delegate calls `claimRedeem`. The lookup is `lastRedeemRequestId[delegate] == 0`, the bucket is empty, and the transfer amount is 0.
7. The share owner calls `claimRedeem`. The id is epoch 1, but `redeemRequestBalance[share owner]` is 0. The transfer amount is 0.
8. The claimable silo still holds 20 assets. Both asset balances and both share balances are 0. The delegate's epoch-1 bucket still records 20 shares that no claim reads.

The control writes `lastRedeemRequestId[receiver] = epochId` and runs the same deposit, approval, close, request, and settle. The delegate's claim then pays 20 assets and the silo balance falls to 0. The owner's claim still pays 0, which is the intended split: the receiver is the claimant.

## Diagrams

```mermaid
flowchart TD
    A["Share owner deposits 20 assets and approves the delegate"] --> B["Delegate requestRedeem sets receiver to the delegate"]
    B --> C["Redeem balance of 20 shares is stored under the delegate"]
    C --> D["VULN lastRedeemRequestId is stored under the share owner"]
    D --> E["settle advances the epoch and moves 20 assets into the claimable silo"]
    E --> F["Delegate claim reads request id 0 and is paid 0"]
    F --> G["Owner claim reads an empty bucket and is paid 0"]
    G --> H["20 assets stay locked and neither party can withdraw"]
```

## Impact

The owner's shares are taken into the redeem flow and the matching assets are locked in the vault's claimable silo. There is no later call that pairs the delegate's balance with the owner's request id, so the loss is permanent until the contract is upgraded. The delegate does not receive the assets either.

## Remediation

In `_createRedeemRequest`, store the epoch on the receiver, the same address whose redeem balance was just increased:

```solidity
lastRedeemRequestId[receiver] = epochId;
```

That is the change Amphor shipped. `claimRedeem` can then see the request when the receiver calls.

## Fix

**Store the redeem request id on the receiver, not the owner.** `_createRedeemRequest` writes
`lastRedeemRequestId[receiver]`, the same address whose `redeemRequestBalance` it has just
credited. This is the fix Amphor shipped in
[PR #103](https://github.com/AmphorProtocol/asynchronous-vault/pull/103). Nothing else changes:
the storage layout, the interface and the claim path are as before.

```diff
         epochs[epochId].redeemRequestBalance[receiver] += shares;
-        // FIX: lastRedeemRequestId[receiver] = epochId;
-        // @> VULN: claimRedeem reads lastRedeemRequestId[msg.sender]; this stores the owner
-        lastRedeemRequestId[owner] = epochId;
+        // FIX: tag the request id on the receiver, whose bucket was just credited (Amphor PR #103)
+        if (lastRedeemRequestId[receiver] != epochId)
+            lastRedeemRequestId[receiver] = epochId;
         if (data.length != 0) revert("receiver hook");
```

**Why it stops the exploit.** The lock comes from the bucket and the request id sitting under
two different addresses: 20 shares under the delegate, epoch 1 under the share owner.
`claimRedeem` looks up both by `msg.sender`. With the fix the delegate's id is 1, so its claim
reads the 20-share bucket and pulls 20 assets out of the claimable silo. The owner's claim pays
0, which is correct because the owner named the delegate as receiver. The PoC's check that the
delegate was paid nothing (`require(delegatePayout == 0)`) reverts with `delegate claimed
assets`, the run is rolled back, and the claimable silo holds 0 assets. Replaying the same steps
outside that check, the delegate receives all 20 assets and the silo is emptied.

**Provenance.** Amphor's "Sherlock fixes" PR #103 (merged 2024-03-25) replaces
`lastRedeemRequestId[owner] = epochId` with the guarded write to `receiver` shown above, which
matches the finding's recommendation. The patch takes only that hunk. The same PR also makes
`_claimRedeem` revert with `NoClaimAvailable` when nothing is claimable and transfers straight
from the silo to the receiver; those changes belong to other findings and are not applied.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to.sol](patch/src/test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to.sol);
[test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to_patch.sol](test/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_delegated_redeem_locks_twenty_assets` (control, original code) | PASS: delegate payout 0, owner payout 0, 20 assets locked in the claimable silo |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `delegate claimed assets`; silo holds 0; replaying the steps pays the delegate 20 assets and empties the silo |
| `test_patched_selfRedeemStillPays` (functionality) | PASS: two requests by the owner for itself in one epoch add up to 20 shares; after `settle()` the claim pays 20 assets |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the request id now written for
the receiver.

## How to reproduce

```bash
cd 30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30917-h-2-calling-requestredeem-with-msgsender-owner-will-lead-to.md
- Sherlock judging: https://github.com/sherlock-audit/2024-03-amphor-judging/issues/85
- Vulnerable function: https://github.com/sherlock-audit/2024-03-amphor/blob/6c797025ffe296e04607abf74400ff2bb36a7de3/asynchronous-vault/src/AsyncSynthVault.sol
- Protocol fix: https://github.com/AmphorProtocol/asynchronous-vault/pull/103
