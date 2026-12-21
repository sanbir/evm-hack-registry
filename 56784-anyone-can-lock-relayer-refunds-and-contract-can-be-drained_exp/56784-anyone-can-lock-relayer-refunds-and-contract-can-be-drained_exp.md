# Across SpokePool: `claimRelayerRefund` clears the wrong refund slot and can be repeated

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

> **Reproduction:** cheatcode-free local synthetic. `SpokePool.claimRelayerRefund` is the audited body. Full trace: [output.txt](output.txt). PoC: [test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained_exp.sol](test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained.md -->
<!-- date: 2024-12 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/options` · `severity/high` · OpenZeppelin Across Protocol SVM Solidity, December 2024

## Key info

| | |
|---|---|
| **Protocol** | Across SpokePool |
| **Finding** | OpenZeppelin, AuditVault 56784, high (published as critical in the report) |
| **Vulnerable code** | `SpokePool.claimRelayerRefund` |
| **Harm** | Attacker extracts 900 RUSD. Victim's 900 credit is set to 0. Pool balance ends at 0 |
| **Chain** | local synthetic |

## TL;DR

The function loads `relayerRefund[token][msg.sender]` and then stores 0 at `relayerRefund[token][refundAddress]`. Those keys are different whenever the caller asks to be paid somewhere else. One call with `refundAddress = victim` deletes the victim's 900 RUSD credit. Nine calls with `refundAddress = attacker` pay 100 RUSD each, because the caller's own credit is never cleared. The pool started with 1000 RUSD and ends at 0.

## The vulnerable code

```solidity
function claimRelayerRefund(address l2TokenAddress, address refundAddress) external {
    uint256 refundAmount = relayerRefund[l2TokenAddress][msg.sender];
    require(refundAmount > 0, "no refund");
    // @> VULN: zeroes refundAddress, not msg.sender, so the caller's credit survives
    relayerRefund[l2TokenAddress][refundAddress] = 0;
    IMini(l2TokenAddress).transfer(refundAddress, refundAmount);
}
```

The fixed body stores 0 at `msg.sender`. The same caller can take 100 RUSD once. A second claim reverts with `no refund`. The victim's 900 credit is still there and pays out in full.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 1000 RUSD"] --> B["Victim credit 900, attacker credit 100"]
    B --> C["Claim with refundAddress = victim"]
    C --> D["Victim slot is written to 0"]
    D --> E["Attacker slot is still 100"]
    E --> F["Nine claims pay the attacker 900 RUSD"]
    F --> G["Pool balance is 0 and the victim cannot claim"]
```

## Fix

**Clear the caller's refund slot, not the payout address.** `claimRelayerRefund` now stores 0 at `relayerRefund[l2TokenAddress][msg.sender]`, the same key it read. Storage layout and the external interface are unchanged. This is the fix Across shipped ([PR 826](https://github.com/across-protocol/contracts/pull/826)).

```diff
     function claimRelayerRefund(address l2TokenAddress, address refundAddress) external {
         uint256 refundAmount = relayerRefund[l2TokenAddress][msg.sender];
         require(refundAmount > 0, "no refund");
-        relayerRefund[l2TokenAddress][refundAddress] = 0;
-        // @> VULN: zeroes refundAddress, not msg.sender, so the caller's credit survives
+        relayerRefund[l2TokenAddress][msg.sender] = 0;
+        // FIX: zeroes msg.sender, the same key the refund was read from
         IMini(l2TokenAddress).transfer(refundAddress, refundAmount);
     }
```

**Why it stops the exploit.** The first claim still pays the caller's 100 RUSD to `refundAddress`, but it now clears the caller's own credit. The second claim reads 0 and reverts with `no refund`, so `run()` reverts and the attacker pulls 0 RUSD. Replaying the same setup on a fresh patched pool leaves the victim's 900 credit intact; the victim can still claim those 900 RUSD.

**Provenance.** OpenZeppelin recommended using the `msg.sender` key instead of `refundAddress`. Across applied that change in [PR 826](https://github.com/across-protocol/contracts/pull/826) (commit `f32fdfb`): `relayerRefund[l2TokenAddress.toAddress()][refundAddress.toAddress()] = 0` became `relayerRefund[l2TokenAddress.toAddress()][msg.sender] = 0`. The patched copy applies the same key change. The comment on the next line is updated so the patched source does not still mark the store as vulnerable. `SpokePoolFixed`, already used by the control test, is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained.sol](patch/src/test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained.sol); [test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained_patch.sol](test/56784-anyone-can-lock-relayer-refunds-and-contract-can-be-drained_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_drains_pool_and_zeroes_victim` (control, original code) | PASS: victim credit 0, attacker haul 900 RUSD, pool left 0 |
| `test_control_zeroes_caller_and_stops` (control, `SpokePoolFixed`) | PASS: one 100 RUSD claim, second claim reverts `no refund`, victim paid 900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no refund`; replay leaves victim credit 900 and pool 900; victim then claims 900 |
| `test_patched_claimToOtherAddressPaysOnce` (honest claim still works) | PASS: 100 RUSD paid once to the chosen address, second claim reverts, other relayer paid 900 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the second `claimRelayerRefund` call, where `require(refundAmount > 0, "no refund")` fails.
