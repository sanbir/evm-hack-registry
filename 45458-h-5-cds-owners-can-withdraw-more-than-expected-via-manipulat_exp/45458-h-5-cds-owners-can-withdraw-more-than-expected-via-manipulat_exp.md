# Autonomint: a replayed excess pays 3,000 USDA instead of 2,000

> **Vulnerability classes:** `vuln/auth/signature-replay` · `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The CDS owner withdraws 3,000 USDA. The current excess would have paid 2,000, so 1,000 belonging to other owners is taken and the CDS is empty |
| **Vulnerable contract** | `CDS.withdraw` / `_verify` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Signed payload is `(excessProfitCumulativeValue, nonce)` and not the deposit index |

## TL;DR

`withdraw` accepts any admin signature over `(excessProfitCumulativeValue, nonce)`. The deposit index is not in the hash, so an older signature with excess 0 still verifies. Profit is `deposited * (valDiff - excess) / 1e11`. With `valDiff = 2e11` and excess 0, a 1,000 deposit pays 2,000 of profit. Principal plus profit is 3,000 USDA. The honest excess of `1e11` would have paid 2,000 total. The extra 1,000 was the other owners' balance, and the CDS is left at 0.

## The vulnerable code

```solidity
bytes32 hash = keccak256(abi.encode(excessProfitCumulativeValue, nonce)); // @> VULN: deposit index is not in the signed payload, so a smaller excess replays
uint256 profit = (depositedAmount * (VAL_DIFF - excessProfitCumulativeValue)) / 1e11;
```

```diff
- bytes32 hash = keccak256(abi.encode(excessProfitCumulativeValue, nonce));
+ bytes32 hash = keccak256(abi.encode(index, excessProfitCumulativeValue, nonce));
```

The signature in the synthetic is a raw `ecrecover` over that hash from the Anvil admin `0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`, produced with `cast wallet sign --no-hash`.

## Root cause

The admin signature authorizes a number, not a specific deposit. Any previously valid smaller `excessProfitCumulativeValue` increases `(valDiff - excess)` and therefore the USDA paid out.

## Preconditions

- The caller has a 1,000 USDA deposit at index 1.
- `valDiff` is `2e11`. The current excess is `1e11`.
- A still-valid signature exists for excess 0 and nonce 1.
- The CDS holds 3,000 USDA, of which 1,000 is owed to other owners.

## Attack walkthrough

1. Deposit index 1 is opened for 1,000 USDA.
2. The CDS is funded with 3,000 USDA.
3. `withdraw` is called with excess 0 and the stale signature.
4. The hash omits the index and recovers the admin.
5. Profit is 2,000. The transfer is 3,000.
6. The CDS balance is 0. The honest payout would have been 2,000.

## Diagrams

```mermaid
flowchart TD
    A["Deposit of 1000 USDA. Current excess would pay 2000 total"] --> B["Owner submits excess 0 with an older admin signature"]
    B --> C["VULN hash covers excess and nonce only"]
    C --> D["ecrecover accepts the signature for this deposit index"]
    D --> E["Profit formula pays 2000 on top of the 1000 principal"]
    E --> F["Owner receives 3000 USDA. Other owners are left with 0"]
```

## Impact

The withdrawing owner receives 3,000 USDA instead of 2,000. The other owners' 1,000 USDA is gone. Binding the deposit index into the signed payload stops the replay.

## Fix

**Bind the owner and deposit index into the signed withdraw payload.** `_verify` takes the
deposit index and hashes `(msg.sender, index, excessProfitCumulativeValue, nonce)` instead of
`(excessProfitCumulativeValue, nonce)`; `withdraw` passes its `index` through. Storage layout and
the external interface are unchanged; only the signed message changes, so the backend must sign
the new payload.

```diff
     function withdraw(uint64 index, uint256 excessProfitCumulativeValue, uint256 nonce, bytes memory signature) external {
-        if (!_verify(excessProfitCumulativeValue, nonce, signature)) revert NotAdmin();
+        if (!_verify(index, excessProfitCumulativeValue, nonce, signature)) revert NotAdmin();
         uint256 depositedAmount = deposits[index];
         uint256 profit = (depositedAmount * (VAL_DIFF - excessProfitCumulativeValue)) / 1e11;
         uint256 pay = depositedAmount + profit;
         usda.transfer(msg.sender, pay);
         paid = pay;
     }
 
-    function _verify(uint256 excessProfitCumulativeValue, uint256 nonce, bytes memory signature) internal view returns (bool) {
-        bytes32 hash = keccak256(abi.encode(excessProfitCumulativeValue, nonce)); // @> VULN: deposit index is not in the signed payload, so a smaller excess replays
-        // FIX: hash = keccak256(abi.encode(index, excessProfitCumulativeValue, nonce));
+    function _verify(uint64 index, uint256 excessProfitCumulativeValue, uint256 nonce, bytes memory signature) internal view returns (bool) {
+        bytes32 hash = keccak256(abi.encode(msg.sender, index, excessProfitCumulativeValue, nonce)); // FIX: the signature binds the owner and the deposit index
+        // A signature issued for one owner's deposit no longer verifies for another (owner, index) pair.
         require(signature.length == 65, "sig");
```

**Why it stops the exploit.** The attack reuses a signature over `(excess = 0, nonce = 1)` that
was never issued for this owner's deposit 1. Under the patched hash `ecrecover` does not return the
admin, `_verify` returns false and `withdraw` reverts with `NotAdmin()` before any profit is
computed. The whole `run()` unwinds: nothing is paid instead of the 3,000 USDA. A genuine admin
signature with excess 0 issued for another owner, or for another of this owner's deposits, is
rejected the same way, while a signature for this owner's deposit 1 at the current excess of
`1e11` still pays the honest 2,000 USDA and leaves the other owners' 1,000.

**Provenance.** The Sherlock finding ([issue 469](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/469))
recommends that one signature can only be used for one CDS owner's specific deposit index. Sherlock
records that Autonomint fixed it in `Autonomint/Blockchain` PR 15, but that repository is private,
so the shipped code could not be checked; the patch applies the recommendation. The diff suggested
under "The vulnerable code" above binds only the index. In the real `CDS` deposit indexes are per
owner (`cdsDetails[msg.sender].cdsAccountDetails[index]`), so index 1 exists for every owner; the
patch binds the owner as well.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat.sol](patch/src/test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat.sol);
[test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat_patch.sol](test/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat_patch.sol)
runs the same `Exploit` against it and signs honest payloads with the Anvil admin key.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_replayed_excess_pays_3000_instead_of_2000` (control, original code) | PASS: owner receives 3,000 USDA, the CDS is left with 0; honest payout is 2,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotAdmin()`; owner and exploit receive 0, `paid` stays 0 |
| `test_patched_signatureForOtherDepositRejected` (replay of a genuine signature) | PASS: excess-0 signatures for another owner and for another index both revert with `NotAdmin()`; the CDS keeps 3,000 USDA |
| `test_patched_honestWithdrawPaysCurrentExcess` (functionality) | PASS: a signature for this owner's deposit 1 at excess `1e11` pays 2,000 USDA; 1,000 stays for the other owners |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed CDS. "Go to the fix" stops on the hash in `_verify` that now covers
the owner and the deposit index.

## How to reproduce

```bash
cd 45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45458-h-5-cds-owners-can-withdraw-more-than-expected-via-manipulat.md
- Sherlock judging issue 469: https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/469
- `CDS.withdraw`: https://github.com/sherlock-audit/2024-11-autonomint/blob/main/Blockchain/Blockchian/contracts/Core_logic/CDS.sol#L279
