# Ethos: growing delegatedValidators blocks a slash

> **Vulnerability classes:** vuln/dos/griefing · vuln/dos/gas-limit · vuln/dos/unbounded-loop

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf.md -->
<!-- date: 2024-04 -->

## Key info

| | |
|---|---|
| **Protocol** | Ethos ServiceManager |
| **Finding** | OtterSec, AuditVault 47343 |
| **Vulnerable code** | `verifyDoubleSigning` loop over `delegatedValidators` |
| **Harm** | The slash reverts out of gas. 1000 STAKE stays with the offender. A one-entry delegation under the same budget moves 1000 STAKE to the treasury |
| **Chain** | local synthetic |

## TL;DR

`verifyDoubleSigning` walks every entry in `delegatedValidators`. `updateDelegation` pushes another entry for the same operator at constant cost and does not cap the array. Six 320-byte pubkeys make that scan cost more than the 130000 gas slash budget. The inner call reverts with empty return data, `slashedAmount` stays 0, and the offender still holds 1000 STAKE. The same function with one short pubkey, under the same budget, slashes 1000 STAKE into the treasury. A length cap of 8 rejects a further push.

## The vulnerable code

```solidity
function verifyDoubleSigning(address operator, DoubleSigningEvidence memory e) external {
    for (uint256 i = 0; i < delegatedValidators.length; i++) {
        if (compareStrings(delegatedValidators[i].validatorPubkey, e.validatorPubkey) &&
            isDelegationSlashable(delegatedValidators[i].endTimestamp))
        {
            timestampValid = true;
            stake = maxUint96(stake, delegatedValidators[i].stake);
        }
    }
}
```

The marker in the synthetic sits on that `for` loop. `compareStrings` walks the stored pubkey byte by byte, which is the linear cost the report describes. The recommended fix is a length cap. The follow-up in the report stores a percentage instead of an ether amount so a full rescan is not required.

## Root cause

Pushing a delegation does not get more expensive as the array grows. Scanning it does. Nothing stops the operator from calling `updateDelegation` again with the same operator and consumer. Once the scan no longer fits in the gas available to a slash, `verifyDoubleSigning` cannot finish, so the stake transfer never runs.

## Preconditions

The offender has one operator record. Each pushed delegation is slashable (`endTimestamp` is max) and carries stake 1000. The slash is invoked with a 130000 gas stipend. That stipend is enough for one short pubkey and not enough for six 320-byte keys. No time warp is used. `gasleft` only salts the last byte of each key so the compiler cannot delete the scan.

## Attack walkthrough

1. `makeKey` builds a 320-byte pubkey. The last byte depends on `gasleft`.
2. `updateDelegation` pushes it. This repeats six times. `delegatedValidators.length` is 6.
3. 1000 STAKE is minted to the offender.
4. `attemptSlash` calls `verifyDoubleSigning` with 130000 gas.
5. The loop starts comparing keys and runs out of gas. Return data is empty. `slashedAmount` is 0.
6. The offender's balance is still 1000 STAKE. The treasury's balance is 0.

The control deploys the same manager with a cap of 8, pushes one short pubkey, approves 1000 STAKE, and calls `attemptSlash` with the same stipend. The call succeeds. The offender's balance is 0 and the treasury holds 1000 STAKE. A ninth push on that capped manager reverts with `length cap`.

## Diagrams

```mermaid
flowchart TD
    A["Operator pushes six delegations with no length cap"] --> B["Offender holds 1000 STAKE"]
    B --> C["Slash is called with a 130000 gas budget"]
    C --> D["VULN: verifyDoubleSigning scans every pubkey"]
    D --> E["The scan runs out of gas and returns no data"]
    E --> F["1000 STAKE stays with the offender and the treasury receives 0"]
    F --> G["Control: one short delegation under the same budget slashes 1000"]
```

## Impact

A double-signing operator keeps 1000 STAKE that the slash was supposed to take. The treasury receives nothing. One honest delegation under the same gas budget is slashed in full. On mainnet the same loop is what the report says can be grown past the block gas limit. This run uses a smaller budget so the revert is visible in one call.

## Fix

**Cap delegatedValidators and the length of each pubkey in updateDelegation.** `updateDelegation`
now always refuses a push once the list holds `MAX_DELEGATIONS` (3) entries, whatever `maxLen` the
deployer passed, and refuses a `validatorPubkey` longer than `MAX_PUBKEY_LENGTH` (32 bytes). The two
bounds are constants. `verifyDoubleSigning`, the storage layout and the interface are unchanged; the
optional `maxLen` cap still applies on top.

```diff
     uint256 public constant SLASH_GAS = 130000;
     uint96 public constant STAKE_N = uint96(1000 ether);
+    // FIX: bound the list and each key, so a full list of the longest keys still scans inside SLASH_GAS
+    uint256 public constant MAX_DELEGATIONS = 3;
+    uint256 public constant MAX_PUBKEY_LENGTH = 32;
```

```diff
     function updateDelegation(string calldata validatorPubkey) external {
         if (maxLen != 0) {
             require(delegatedValidators.length < maxLen, "length cap");
         }
+        require(delegatedValidators.length < MAX_DELEGATIONS, "length cap"); // FIX: the list cannot grow without bound
+        require(bytes(validatorPubkey).length <= MAX_PUBKEY_LENGTH, "pubkey length"); // FIX: nor can the cost of one compare
         delegatedValidators.push(
             Delegation({validatorPubkey: validatorPubkey, endTimestamp: type(uint256).max, stake: STAKE_N})
         );
```

**Why it stops the exploit.** The attack needs `delegatedValidators` to hold more than a slash can
scan. With the fix the scan has a ceiling: the longest list the manager accepts (3 keys of 32 bytes,
each compared in full) is slashed with 126472 gas, inside the 130000 budget, and moves 1000 STAKE to
the treasury. The attacker's first push carries a 320-byte key, so `updateDelegation` reverts with
`pubkey length` and the whole `run()` unwinds: the list stays empty, no STAKE is minted to the
offender and the treasury and offender both hold 0.

**Provenance.** OtterSec's recommendation has two parts: enforce a length limit on the delegators
array (their example is 100) and add a public method to clear it. The report states the issue was
fixed in commit `6795911`, with a follow-up in `6120463` that stores the delegation as a percentage
instead of an ether amount. The Ethos-Works/ethos repository is not public, so that code could not be
read and the patch is the recommendation's length cap, not the shipped diff. Two deviations: the cap
is sized to this model's 130000 gas slash budget (3 entries) instead of the 30M block gas limit (100);
and the report's bound assumes keys of a bounded size, while this PoC grows the scan with 320-byte
strings, so the patch also bounds one key to 32 bytes: a raw, unencoded key size, chosen to fit this
model's gas budget (the honest key in the tests is 22 bytes). A real deployment that
stores keys as encoded strings (64 hex or 44 base64 characters) would need a larger bound, with the
list cap resized to match. Without some key bound, one long key would exceed the budget under any
list cap.

**Known limitation: the cap can be filled.** The report itself warns that the cap creates a second
problem: an attacker may block stake updates "by deliberately reaching the length limit". This patch
has that problem. `updateDelegation` has no access check in this model, so any caller can fill the 3
slots, and after that no delegation can ever be registered again. An honest operator that updates its
delegation repeatedly is also refused after its 3rd push (`test_patched_fullListStillSlashedWithinBudget`
shows the 4th push reverting with `length cap`). The patch does not add the clear method: in this
model every entry stays slashable (`endTimestamp` is the maximum), so a method that clears entries
would also let the offender delete the delegations a slash needs, and there is no expired entry that
could be pruned safely. The protocol's answer to the lockout was the follow-up `6120463`, which this
model does not reproduce. The patch fixes the denial of slashing; this liveness issue is left
unaddressed.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf.sol](patch/src/test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf.sol);
[test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf_patch.sol](test/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_griefedSlashRevertsAndStakeStays` (control, original code) | PASS: 6 delegations, the slash reverts with empty data, the offender keeps 1000 STAKE, the treasury gets 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `pubkey length`; 0 delegations, offender 0 STAKE, treasury 0, `slashedAmount` 0 |
| `test_patched_fullListStillSlashedWithinBudget` (functionality) | PASS: 3 keys of 32 bytes are accepted, a 4th is refused with `length cap`; the slash needs 126472 of 130000 gas and moves 1000 STAKE to the treasury |
| `test_patched_oneDelegationSlashesN` (functionality) | PASS: one normal delegation is slashed for 1000 STAKE |
| `test_patched_longKeyRejected` (functionality) | PASS: a 33-byte key is refused on an empty list |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the key-length check in
`updateDelegation` that refuses the first 320-byte delegation.

## How to reproduce

```bash
cd 47343-denial-of-slashing-ottersec-none-ethos-evm-pdf_exp
forge test -vv
```

`run()` does not warp. The pushes and the reverting slash happen in one call.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47343-denial-of-slashing-ottersec-none-ethos-evm-pdf.md
- OtterSec Ethos EVM review (24 April 2024): https://osec.io/reports/a1b6d78b-c982-421d-b116-eb9d28077075
- Protocol: https://www.ethosstake.com/
- Reviewed tree: https://github.com/Ethos-Works/ethos (patches noted as commits `6795911` and `6120463`)
