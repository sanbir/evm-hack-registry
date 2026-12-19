# Teller — a zero-value transferFrom clears a lender's prepared share burn

> **Vulnerability classes:** `vuln/dos/griefing` · `vuln/dos/frozen-funds`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their_exp.sol](test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a prepared withdrawal of **100** underlying reverts, and the tokens stay in the group |
| **Protocol** | Teller `LenderCommitmentGroupShares._afterTokenTransfer` |
| **Vulnerable code** | the hook clears the prepared burn even when `amount` is 0 |
| **Bug class** | ERC-20 4.8 `transferFrom(0)` resets the withdrawal delay |
| **Finding** | Sherlock #24 — Teller lender groups, November 2024 · id 44213 |
| **Report** | [Sherlock issue 24](https://github.com/sherlock-audit/2024-11-teller-finance-update-judging/issues/24) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

Lender group shares cannot be burned until `prepareSharesForBurn` has aged past `withdrawDelay`. Any transfer of those shares calls `_afterTokenTransfer`, which zeroes the prepared amount and stamps `block.timestamp`.

OpenZeppelin ERC-20 4.8 allows `transferFrom(from, to, 0)` with a zero allowance: `0 >= 0` passes, and the hook still runs. No shares move. The victim's burn then reverts with "Shares not prepared for withdraw", and 100 underlying stays in the contract.

The victim's prepare is stored with timestamp 0 so this block stands in for a delay that already elapsed. Repeating the 0-transfer each time the victim prepares again keeps the funds locked. The fixed hook rejects `amount == 0`, and the burn then pays the 100 underlying.

## The vulnerable code

```solidity
function _afterTokenTransfer(address from, address, uint256) internal {
    poolSharesPreparedToWithdrawForLender[from] = 0;
    poolSharesPreparedTimestamp[from] = block.timestamp; // @> VULN: amount 0 still restarts the delay
}
```

```diff
 function _afterTokenTransfer(address from, address, uint256 amount) internal {
+    if (amount == 0) return;
     poolSharesPreparedToWithdrawForLender[from] = 0;
     poolSharesPreparedTimestamp[from] = block.timestamp;
 }
```

## Attack walkthrough

1. The victim has 100 shares prepared, and the timestamp is already older than the delay. The group holds 100 underlying. The attacker has no allowance.
2. The attacker calls `transferFrom(victim, victim, 0)`. The allowance check passes.
3. The hook sets the prepared amount to 0 and the timestamp to now.
4. `burn` reverts. The victim's underlying balance stays 0. The group still holds 100.

## Diagrams

```mermaid
flowchart TD
  A["Victim has a prepared burn past the delay"] --> B["Attacker calls transferFrom of 0"]
  B --> C["Allowance check passes because 0 is at least 0"]
  C --> D["Hook clears the prepared amount and restarts the timestamp"]
  D --> E["burn reverts and 100 underlying stays locked"]
```

## Impact

Any lender who has prepared a withdrawal can be reset by an unprivileged caller, forever, at the cost of a zero-value transfer. The underlying they were about to receive stays in the group. In this run that is 100 tokens.

## Sources

- [AuditVault 44213](https://github.com/Auditware/AuditVault/blob/main/findings/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.md)
- [Sherlock judging issue 24](https://github.com/sherlock-audit/2024-11-teller-finance-update-judging/issues/24)
- [Contest repo](https://github.com/sherlock-audit/2024-11-teller-finance-update) — `LenderCommitmentGroupShares._afterTokenTransfer`

## Fix

**Skip the prepared-burn reset when the transferred amount is zero.** `_afterTokenTransfer` now clears `poolSharesPreparedToWithdrawForLender` and stamps `poolSharesPreparedTimestamp` only when `amount > 0`. Storage layout and the external interface are unchanged. This is the fix Teller shipped ([PR #76](https://github.com/teller-protocol/teller-protocol-v2-audit-2024/pull/76)).

```diff
-    function _afterTokenTransfer(address from, address, uint256) internal {
-        poolSharesPreparedToWithdrawForLender[from] = 0;
-        poolSharesPreparedTimestamp[from] = block.timestamp; // @> VULN: amount 0 still clears the prepared burn and restarts the delay
+    function _afterTokenTransfer(address from, address, uint256 amount) internal {
+        if (amount > 0) { // FIX: skip the reset when no shares moved
+            poolSharesPreparedToWithdrawForLender[from] = 0;
+            poolSharesPreparedTimestamp[from] = block.timestamp;
+        }
     }
```

**Why it stops the exploit.** The attack is a `transferFrom(victim, victim, 0)` with no allowance. That call still succeeds, and the hook still runs, but `amount` is 0 so the prepare is left at 100 ether and the timestamp stays 0. The exploit's check that the prepare was cleared then reverts with `prepared amount cleared`. After the same delay the owner burn pays the victim 100 underlying and the group balance goes to 0.

**Provenance.** Sherlock issue 24 recommended skipping the hook when `amount` is 0. Teller shipped that check in [PR #76](https://github.com/teller-protocol/teller-protocol-v2-audit-2024/pull/76) (commit `05bc06a`): the two resets sit inside `if (amount > 0)`. The patch applies that guard to this PoC's hook and names the previously unused `amount` parameter. The PoC's own `LenderCommitmentGroupSharesFixed` control rejects `amount == 0` inside `transferFrom`; that is not the protocol fix. The TL;DR line that the fixed hook "rejects" `amount == 0` describes that control contract, not the shipped change: the shipped hook skips the reset and still lets a 0-value transfer succeed.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.sol](patch/src/test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their.sol); [test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their_patch.sol](test/44213-h-1-lender-group-members-can-be-prevented-from-burning-their_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_zero_transfer_locks_the_prepared_withdrawal` (control, original code) | PASS: prepare cleared, victim unpaid, 100 underlying stays in the group |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `prepared amount cleared`; prepare stays 100 ether; after the delay the burn pays the victim 100 underlying |
| `test_patched_zeroTransferLeavesPrepareAndBurnPays` (functionality) | PASS: 0-value `transferFrom` succeeds, prepare and timestamp stay put, burn pays 100 underlying |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed shares contract. "Go to the fix" stops on the `amount > 0` check that now skips the reset.
