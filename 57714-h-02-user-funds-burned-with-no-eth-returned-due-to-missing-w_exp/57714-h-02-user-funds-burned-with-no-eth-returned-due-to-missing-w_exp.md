# Mystic — validator unstake burns frxETH and never records the withdrawal

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_exp.sol](test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 10 frxETH is burned and **10 WETH** is stuck in the minter |
| **Protocol** | Mystic `stPlumeMinter` |
| **Vulnerable code** | `return amountUnstaked` before `withdrawalRequests[msg.sender]` is written |
| **Bug class** | Validator fallback returns the unstaked amount and skips the request |
| **Finding** | Kann — Mystic Finance RWA, 6 June 2025 · id 57714 |
| **Report** | [Kann Audits, June 2025](https://kannaudits.com/audits/mystic-finance-rwa-review-june-2025) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`unstakeFromValidator` burns the caller's frxETH, then takes the validator branch because `currentWithheldETH` is 0. That branch releases the ETH into the minter and **returns** `amountUnstaked`. The assignment of `withdrawalRequests[msg.sender]` sits after the branch, so it never runs.

`withdraw` reads that mapping. The amount is 0, so the user is paid nothing. **10 WETH** stays in the minter. The user's frxETH balance is 0.

## The vulnerable code

```solidity
if (_validatorId != 0) {
    amountUnstaked += remainingToUnstake;
    plume.release(address(this), remainingToUnstake);
    // @> VULN: return amountUnstaked before withdrawalRequests[msg.sender] is written
    return returned;
}
withdrawalRequests[msg.sender] = WithdrawalRequest({amount: amountUnstaked, timestamp: block.timestamp});
```

The audited `_unstake` returns on the explicit-validator path before the request is stored. `withdraw` then uses `request.amount`, which is still 0.

## Root cause

The burn happens before the branch. The validator path treats the returned value as the whole result and never writes the mapping the withdrawal reads.

## Preconditions

- `currentWithheldETH` is below the unstake amount, here 0.
- The caller passes a non-zero validator id.
- The validator holds the 10 WETH the shares represent.

## Attack walkthrough

1. The staker holds 10 frxETH. The validator holds 10 WETH.
2. `unstakeFromValidator(10 ether, 1)` burns the frxETH and releases the WETH into the minter.
3. The function returns 10 and skips the request write.
4. `withdraw` reads amount 0 and transfers nothing.
5. The minter still holds 10 WETH. The user holds neither token.

Control: the same call writes `withdrawalRequests[msg.sender] = 10 ether` before returning. `withdraw` then pays the 10 WETH and the minter balance is 0.

## Diagrams

```mermaid
flowchart TD
  A["Burn 10 frxETH"] --> B["Validator releases 10 WETH"]
  B --> C["Return before the request write"]
  C --> D["withdraw reads amount 0"]
  D --> E["10 WETH stays in the minter"]
```

## Impact

The staker loses **10 frxETH** and receives **0 WETH**. The 10 WETH is in the minter with no request that can pay it out. There is no second unstake: a non-zero request is required to be empty, but the user's shares are already burned.

## Remediation

Write `withdrawalRequests[msg.sender]` before returning from the validator branch, using the same `amountUnstaked` the function returns.

## Fix

**Remove the early return so the validator unstake records the withdrawal request.** The
explicit-validator branch of `_unstake` no longer returns on its own: it ends after
`plume.release` and falls through to the `withdrawalRequests[msg.sender]` write that the other
paths already reach. Nothing else changes: the storage layout, the interface, the guards and
`withdraw` are as before.

```diff
             if (_validatorId != 0) {
                 amountUnstaked += remainingToUnstake;
                 plume.release(address(this), remainingToUnstake);
-                uint256 returned = amountUnstaked;
-                // @> VULN: return amountUnstaked before withdrawalRequests[msg.sender] is written
-                return returned;
+                // FIX: no early return. The validator path falls through to the
+                // withdrawalRequests write below, so withdraw() can pay what was
+                // unstaked (Mystic's remediation commit bde77bc removed this return).
             }
         }
         withdrawalRequests[msg.sender] = WithdrawalRequest({amount: amountUnstaked, timestamp: block.timestamp});
```

**Why it stops the exploit.** The harm is the burn with no request: `unstakeFromValidator(10 ether, 1)`
burned 10 frxETH, released 10 WETH into the minter and returned before the request was stored, so
`withdraw` paid 0. With the fix the same call stores a 10e18 request and `withdraw` pays the 10 WETH
back to the staker, leaving 0 in the minter. The run's check that the request is empty
(`require(requestAmount == 0)`) reverts with `request missing`, the whole run is rolled back, and
the staker keeps its 10 frxETH while the validator keeps its 10 WETH.

**Provenance.** Kann's finding H-02 (team response: Fixed). Mystic's
[remediation commit bde77bc](https://github.com/mystic-finance/Liquid-Staking/commit/bde77bc4e41e8e8084579f098dbecda38b36d87e)
(8 June 2025) deletes the `return amountUnstaked;` at the end of the `_validatorId != 0` branch of
`stPlumeMinter._unstake`, so that branch reaches the shared request write. The patch applies only
that removal. The same commit also limits the validator loop to `_validatorId == 0`, caps the
validator amount at the minter's stake and adds a `deficit` field to `WithdrawalRequest`; the PoC's
reduced minter has no counterpart for those, so they are left out. This matches the Remediation
above: the request is written with the same `amountUnstaked` the function returns.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.sol](patch/src/test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.sol);
[test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_patch.sol](test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own test,
[test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_exp.sol](test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_exp.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_validator_unstake_burns_frx_and_pays_zero` (control, original code) | PASS: 10 frxETH burned, request 0, `withdraw` pays 0, 10 WETH stuck in the minter |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `request missing`; the staker keeps 10 frxETH, the minter holds 0 WETH, the validator keeps 10 WETH, no request left |
| `test_patched_validatorUnstakeIsPaidOut` (functionality) | PASS: the validator unstake burns 10 frxETH, records a 10e18 request, and `withdraw` pays 10e18 WETH; the minter ends at 0 |
| `test_patched_pendingRequestBlocksSecondUnstake` (functionality) | PASS: a second unstake while a request is pending reverts with `Withdrawal already requested`; two unstake/withdraw rounds pay all 20 WETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed minter. "Go to the fix" stops on the `withdrawalRequests[msg.sender]`
write that the validator path now reaches.

## Sources

- [AuditVault finding 57714](https://github.com/Auditware/AuditVault/blob/main/findings/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.md)
- [Kann Audits, Mystic Finance RWA, 6 June 2025](https://kannaudits.com/audits/mystic-finance-rwa-review-june-2025)
- [stPlumeMinter at a7a86bd](https://github.com/mystic-finance/Liquid-Staking/blob/a7a86bdc3d65c5c2512fe6a835c10b4bc2d4315d/src/stPlumeMinter.sol)

### Taxonomy

- `vuln/logic/incorrect-state-transition` · `vuln/dos/frozen-funds`
