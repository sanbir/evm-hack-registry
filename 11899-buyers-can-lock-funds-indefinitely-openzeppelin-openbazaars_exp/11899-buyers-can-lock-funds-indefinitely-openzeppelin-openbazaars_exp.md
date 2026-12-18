# Buyer top-up locks 1,000 CASH past the seller timeout

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars.md -->
<!-- date: 2018-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 CASH plus the 1 wei top-up stay in escrow. The seller release reverts |
| **Vulnerable contract** | `Escrow.addTokensToTransaction` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block timestamp 7200 · 2018-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Any buyer top-up sets `lastModified` to now, so `isTimeLockExpired` stays false |

## TL;DR

A funded escrow with a 1 hour `timeoutHours` can be released by the seller once `block.timestamp - lastModified` is greater than 3600 seconds, even when the three signatures are not present. `addTokensToTransaction` lets the buyer add any positive amount and sets `lastModified = block.timestamp`. After a 1 wei top-up the elapsed time is 0, the timeout check fails, and `execute` reverts with the under-threshold error. 1,000 CASH stays in the contract. A second trade that the buyer does not refresh, opened long enough ago that the same 1 hour timeout has passed, releases 1,000 CASH to the seller.

## Background

OpenZeppelin reviewed OpenBazaar's escrow at commit `c4f02cdd41cb85d28bba637a01f20a8ee8bb04bd`. `Escrow_v1_0` holds buyer funds until enough owners sign or, after `timeoutHours`, the seller executes alone. `lastModified` is the start of that clock. `addFundsToTransaction` and `addTokensToTransaction` both assign `lastModified = block.timestamp`. A buyer who keeps topping up by a tiny amount never lets the clock finish. With `threshold` above the seller's single signature, nobody else can release either, until the buyer stops.

## The vulnerable code

```solidity
t.value += value;
// @> VULN: topping up resets lastModified, so the seller timeout never elapses
emit FundAdded(scriptHash, msg.sender, value); t.lastModified = block.timestamp;
```

The audited timeout check is unchanged:

```solidity
function isTimeLockExpired(uint32 timeoutHours, uint256 lastModified) public view returns (bool expired) {
    uint256 timeSince = block.timestamp - lastModified;
    expired = (timeoutHours == 0 ? false : timeSince > uint256(timeoutHours) * 3600);
}
```

`timeoutHours == 0` never expires. A positive timeout expires only when `timeSince` is strictly greater than `timeoutHours * 3600`. This reduction uses 1 hour. The replay timestamp is 7200, so a trade whose `lastModified` is still 0 is expired. A trade refreshed in this block is not.

## Root cause

The clock is the time since the last modification, and every top-up is a modification. The buyer is allowed to modify the funded trade. There is no cap on how many times, and the new timestamp replaces the old one instead of preserving the original fund time.

## Preconditions

- The trade is funded, `timeoutHours` is 1, and release needs the seller plus an expired lock because the signature count is under the threshold.
- The block timestamp is 7200. A trade with `lastModified` of 0 has aged 2 hours.
- The buyer can call `addTokensToTransaction` with 1 wei. That is the whole attack.
- The control trade is the same shape and is not topped up.

## Attack walkthrough

1. The control trade is funded with 1,000 CASH and `lastModified` 0. The seller calls `execute`. The lock is expired. The seller's balance is 1000000000000000000000 ([output.txt:7](output.txt)).
2. The attack trade is funded with another 1,000 CASH, also old enough to release.
3. The buyer transfers 1 wei into it. `lastModified` becomes 7200. `isTimeLockExpired` is false.
4. The seller's `execute` reverts. `attackReleased` is 0 ([output.txt:9](output.txt)). The escrow balance is 1000000000000000000001 ([output.txt:11](output.txt)).
5. `[PASS]` ([output.txt:4](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Old["Trade funded 2 hours ago with 1000 CASH"] --> Top["Buyer adds 1 wei"]
    Top --> Reset["lastModified is set to the current timestamp"]
    Reset --> Wait["Elapsed time is 0 so the 1 hour lock is not expired"]
    Wait --> Revert["Seller execute reverts"]
    Revert --> Lock["1000 CASH plus 1 wei stays in escrow"]
    Lock --> Control["A trade that was not topped up releases 1000 CASH"]
```

## Impact

The attack escrow still holds 1,000 CASH plus the 1 wei the buyer added. The seller received nothing from that trade. The control trade, identical except for the missing top-up, paid the seller 1,000 CASH. Repeating the 1 wei top-up before each attempt keeps the attack funds locked for as long as the buyer wants.

## Remediation

Do not move `lastModified` on a top-up, or keep a separate `createdAt` that `isTimeLockExpired` reads. The report's other suggestion is a cap on how many times a funded trade can be modified. Either one lets the seller timeout make progress.

```diff
- transactions[scriptHash].lastModified = block.timestamp;
+ // keep the original lastModified so a top-up cannot restart the seller timeout
```

## Fix

**Stop buyer top-ups from resetting the trade's lastModified.** `addTokensToTransaction` still
adds the top-up to `value` and emits `FundAdded`, but no longer writes
`lastModified = block.timestamp`. Nothing else changes: the storage layout, the interface and
`isTimeLockExpired` are as before. This is the fix OpenBazaar shipped
([commit 452a206](https://github.com/OpenBazaar/smart-contracts/commit/452a2067404818e428fae4f30bca78618cbc5d0a),
merged in [PR #9 "Audit fixes"](https://github.com/OpenBazaar/smart-contracts/pull/9)).

```diff
         require(value > 0, "Value must be greater than zero.");
         require(token.transferFrom(t.buyer, address(this), value), "token");
         t.value += value;
-        // @> VULN: topping up resets lastModified, so the seller timeout never elapses
-        emit FundAdded(scriptHash, msg.sender, value); t.lastModified = block.timestamp;
+        // FIX: a top-up no longer touches lastModified (OpenBazaar PR #9, commit 452a206)
+        emit FundAdded(scriptHash, msg.sender, value);
     }
```

**Why it stops the exploit.** The attack is the 1 wei top-up that moved `lastModified` to the
current timestamp. With the fix the top-up only raises `value` to 1,000 CASH plus 1 wei;
`lastModified` stays 0, so at timestamp 7200 the trade has aged 7200 seconds, more than the
3600-second timeout, and the seller's `execute` succeeds. The run's check that the funds stayed
locked (`require(!attackReleased)`) reverts with `attack released` and the run is rolled back.
Replaying the same steps one by one on the patched escrow, the seller receives
2000000000000000000001 (both trades plus the top-up) and the escrow holds 0.

**Provenance.** OpenZeppelin's recommendation was to track and limit the number of times a
transaction can be modified. OpenBazaar instead removed the `lastModified` write from both
`addFundsToTransaction` and `addTokensToTransaction`; the current `Escrow.sol` still has no such
write. This reduction models only `addTokensToTransaction`, so the patch removes that one write.
The Remediation section above calls the modification cap "the report's other suggestion"; it is
the report's only suggestion, and not moving `lastModified` is what OpenBazaar shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars.sol](patch/src/test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars.sol);
[test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars_patch.sol](test/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_buyer_top_up_keeps_N_locked_and_control_releases` (control, original code) | PASS: control released 1000000000000000000000, attack released 0, locked 1000000000000000000001 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `attack released`; step-by-step replay leaves `lastModified` 0 after the top-up, seller receives 2000000000000000000001, escrow holds 0 |
| `test_patched_topUpAddsValueAndTimeoutStillHolds` (functionality) | PASS: release reverts at exactly 1 hour, only the buyer can top up, the top-up adds to `value`, release at 1 hour + 1 s pays the full 1,005 CASH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed escrow. "Go to the fix" stops on the top-up line that no longer
writes `lastModified`.

## How to reproduce

```bash
cd 11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars_exp
forge test -vv
```

The Foundry test warps to timestamp 7200 before `run()`. `run()` itself does not warp. The playground uses the same timestamp for the whole replay.

## Sources

- AuditVault finding: [11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars](https://github.com/Auditware/AuditVault/blob/main/findings/11899-buyers-can-lock-funds-indefinitely-openzeppelin-openbazaars.md)
- OpenZeppelin, OpenBazaar escrow audit: https://blog.openzeppelin.com/openbazaars-escrow-audit/
- `OpenBazaar/smart-contracts` `c4f02cdd41cb85d28bba637a01f20a8ee8bb04bd` `contracts/escrow/Escrow_v1_0.sol` `addTokensToTransaction`, `isTimeLockExpired`
