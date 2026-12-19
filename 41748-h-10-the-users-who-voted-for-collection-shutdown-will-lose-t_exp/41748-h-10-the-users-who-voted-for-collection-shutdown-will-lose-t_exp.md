# Flayer: cancelling a collection shutdown does not return the votes

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Two voters lose 1 collection token each. The shutdown contract keeps both |
| **Vulnerable contract** | `CollectionShutdown.cancel` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2024-08 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | State deleted without refunding escrowed votes |

## TL;DR

`_vote` pulls a voter's entire collection-token balance into `CollectionShutdown`. Once quorum is reached and total supply grows past `MAX_SHUTDOWN_TOKENS`, `cancel()` deletes the shutdown record and emits nothing back. Both voters stay at 0. The contract still holds 2 tokens.

## Background

Sherlock contest `2024-08-flayer`, issue 261, reported by g and many others. The judging proof mints extra supply so `cancel` passes the total-supply check, then logs both voter balances as 0.

## The vulnerable code

```solidity
params.collectionToken.transferFrom(msg.sender, address(this), userVotes);
// ...
delete _collectionParams[_collection]; // @> VULN: vote escrow is deleted and never refunded
```

The report's fix records the voter list and transfers `shutdownVoters[collection][voter]` back before the delete.

## Root cause

The escrow is recorded in `shutdownVoters`, but `cancel` only deletes `_collectionParams`. There is no loop that pays the voters.

## Preconditions

- Two holders vote with 1 token each, so quorum is met.
- Someone mints one more token so `totalSupply` is above `MAX_SHUTDOWN_TOKENS`.
- `cancel` is called.

## Attack walkthrough

1. Voter 1 and voter 2 each receive 1 collection token. A third token is minted to another address.
2. Each vote transfers the voter's full balance into the shutdown contract.
3. `canExecute` becomes true.
4. `cancel` sees supply 3 above the cap of 2 and deletes the record.
5. Both voter balances are 0. The contract balance is 2.

## Diagrams

```mermaid
flowchart TD
    A["Two voters each hold 1 collection token"] --> B["vote pulls both balances into the contract"]
    B --> C["Quorum is reached"]
    C --> D["Extra supply lets cancel pass the cap"]
    D --> E["VULN delete drops the vote record"]
    E --> F["Voters stay at 0 and the contract keeps 2 tokens"]
```

## Impact

Each voter loses the collection tokens they escrowed. In this run that is 1 token per voter, 2 tokens held by `CollectionShutdown` after the shutdown can no longer execute. The control `cancelFixed` returns both tokens and leaves the contract at 0.

## Remediation

Track voters and, inside `cancel`, transfer each recorded vote back before deleting the shutdown state, as recommended on issue 261.

## Fix

**Return each collection's escrowed votes before cancelling.** `cancel` keeps a list of voters for each collection and transfers that voter's `shutdownVoters` balance back before it deletes `_collectionParams`. `vote` and `cancel` keep their signatures. The new list is appended after `cancelled`. `CollectionShutdownFixed` is unchanged.

```diff
     bool public cancelled;
+    // Voters who escrowed tokens for a collection, so cancel can return them.
+    mapping(address => address[]) internal votersByCollection;

         params.shutdownVotes += uint96(userVotes);
+        if (shutdownVoters[_collection][msg.sender] == 0) votersByCollection[_collection].push(msg.sender);
         shutdownVoters[_collection][msg.sender] += userVotes;

-        delete _collectionParams[_collection]; // @> VULN: vote escrow is deleted and never refunded
-        // FIX: transfer shutdownVoters[_collection][voter] back to each voter before delete
+        address[] memory voters = votersByCollection[_collection];
+        uint256 n = voters.length;
+        for (uint256 i; i < n; ++i) {
+            address voter = voters[i];
+            uint256 owed = shutdownVoters[_collection][voter];
+            if (owed == 0) continue;
+            delete shutdownVoters[_collection][voter];
+            params.collectionToken.transfer(voter, owed); // FIX: return the escrowed vote
+        }
+        delete votersByCollection[_collection];
+        delete _collectionParams[_collection];
         cancelled = true; // STORY5
```

**Why it stops the exploit.** The run still escrows 1 token from each of two voters, then calls `cancel` once total supply is 3. The patched `cancel` transfers 1 token back to each voter and leaves the shutdown contract at 0. `run` then requires voter 1's balance to still be 0, so it reverts with `voter1 refunded` and the whole run rolls back: total supply is 0 and the shutdown contract holds nothing. The same votes and `cancel`, without that require, leave each voter at 1 ether, the third holder's 1 ether untouched, and the contract at 0. `cancel` still reverts with `ShutdownNotReachedQuorum` before the second vote, and with `InsufficientTotalSupplyToCancel` while supply is 2 ether; in both cases the escrow stays in the contract.

**Provenance.** This is the refund recommended on Sherlock 2024-08-flayer [issue 261](https://github.com/sherlock-audit/2024-08-flayer-judging/issues/261) (Sponsor Confirmed, Will Fix). No public fix commit was found in [sherlock-audit/2024-08-flayer](https://github.com/sherlock-audit/2024-08-flayer). The sample uses one global `votersList` and leaves `shutdownVoters` in place, so the same address is not recorded on a later vote. The patch stores one list per collection, because `cancel` takes a collection, and deletes that voter's `shutdownVoters` entry before the transfer. The list is the internal `votersByCollection` because `CollectionShutdownFixed` in this file already declares `votersList`; that control contract is left as it was. This model has no `reclaimVote`, so the sample's `reclaimVote` edit is not applied. Who may call `cancel` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t.sol](patch/src/test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t.sol);
[test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t_patch.sol](test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t_patch.sol)
runs the same `Exploit` against it.

```bash
cd 41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cancel_keeps_both_votes` (control, original code) | PASS: both voters at 0, shutdown contract holds 2 ether |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `voter1 refunded`; supply and the shutdown balance stay 0. The same steps without that require refund 1 ether to each voter and leave the contract at 0 |
| `test_patched_cancelRefundsEscrowedVotes` (functionality) | PASS: cancel before quorum, and at supply 2 ether, reverts with the escrow still held. After the extra token each voter is at 1 ether, the third holder keeps 1 ether, and the contract is at 0. After `init`, a second cancel refunds 1 ether to each voter again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the transfer that returns `shutdownVoters[collection][voter]`.

## How to reproduce

```bash
cd 41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t_exp
forge test -vv
```

`test_exploit_cancel_keeps_both_votes` asserts both voters at 0 and the contract at 2 ether. `test_control_cancel_refunds_voters` asserts both voters back at 1 ether. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t.md
- Sherlock judging: https://github.com/sherlock-audit/2024-08-flayer-judging/issues/261
- `cancel`: https://github.com/sherlock-audit/2024-08-flayer/blob/main/flayer/src/contracts/utils/CollectionShutdown.sol#L390-L405
- `_vote`: https://github.com/sherlock-audit/2024-08-flayer/blob/main/flayer/src/contracts/utils/CollectionShutdown.sol#L191-L214
