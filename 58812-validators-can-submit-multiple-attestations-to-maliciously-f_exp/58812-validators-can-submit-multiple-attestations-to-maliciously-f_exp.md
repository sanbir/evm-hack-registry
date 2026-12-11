# Powerloom: one validator finalizes a batch by attesting twice

> **Vulnerability classes:** vuln/logic/missing-check · vuln/governance/proposal-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58812-validators-can-submit-multiple-attestations-to-maliciously-f.md -->
<!-- date: 2024-03 -->


`submitBatchAttestation` counts a vote for the supplied root and never checks `attestationsReceived`. The finalization threshold is 2. One registered validator submits the same malicious root twice, the second vote crosses the threshold, and the 100 token batch settlement is paid to that validator.

```solidity
// Missing: require(!attestationsReceived[batch][tx.origin]);
votes[batch][root] += 1; // @> VULN
if (votes[batch][root] >= THRESHOLD && !finalized[batch]) {
    finalized[batch] = true;
    reward.transfer(msg.sender, SETTLEMENT);
}
```

## Diagrams

```mermaid
flowchart TD
    A["One validator is registered and the threshold is 2"] --> B["Validator attests a malicious root"]
    B --> C["Vote count becomes 1 and the batch stays open"]
    C --> D["The same validator attests the same root again"]
    D --> E["Vote count becomes 2 and the root is finalized"]
    E --> F["100 settlement tokens are paid to that validator"]
```

## Impact

The malicious root is finalized with `votes == 2` from a single validator. The validator receives 100 settlement tokens. With the missing check restored, the second attestation reverts, the batch stays open, and the 100 token escrow stays in the contract.

## Fix

**Reject a second attestation from the same validator for the same batch.**
`submitBatchAttestation` now checks the existing `attestationsReceived` flag for the calling
validator, reverts with `E40` if it is set, and sets it before the vote is counted. Nothing
else changes: no new state, same storage layout and interface. This is the guard Powerloom
shipped for the audit finding ([protocol-contracts commit b561103](https://github.com/powerloom/protocol-contracts/commit/b561103d11eff5e71df549fd199b3dd5280f540a)).

```diff
     function submitBatchAttestation(address market, string calldata batchCid, uint256 epochId, bytes32 root) external {
         require(isValidator[msg.sender], "validator");
         bytes32 batch = keccak256(abi.encode(market, batchCid, epochId));
-        // Missing: require(!attestationsReceived[batch][tx.origin]);
-        // @> VULN:
+        require(!attestationsReceived[batch][msg.sender], "E40"); // FIX: one attestation per validator per batch
+        attestationsReceived[batch][msg.sender] = true;
         votes[batch][root] += 1;
         if (votes[batch][root] >= THRESHOLD && !finalized[batch]) {
             finalized[batch] = true;
```

**Why it stops the exploit.** The attack needs two votes from one validator on the same batch.
The first attestation passes the check and sets the flag, leaving one vote, below the
threshold of 2. The second attestation for the same market, batch cid and epoch finds the flag
set and reverts with `E40` before a vote is counted, which rolls back the whole `run()`. No root
is finalized and the 100 PLSET settlement stays in the DataMarket. Two different validators
still finalize a batch as before, and the same validator can attest the next epoch's batch.

**Provenance.** Quantstamp's Powerloom L2 report (POW-2, status Fixed) recommended
`require(!attestationsReceived[batchCid][tx.origin])`. Powerloom's commit b561103 added a
`validatorAttestationsReceived[validator][epochId][batchCid]` flag with `require(..., "E40")`,
and commit 60e7a84 (merged as the fix-review commit f0e7c3a) keyed it by the authenticated
`_sender` instead of `tx.origin` (the change the report's `tx.origin` finding, POW-5, asks for). In this PoC the
`batch` key already hashes the market, batch cid and epoch, so the existing
`attestationsReceived[batch]` mapping is that same per-validator, per-epoch, per-batch flag; the
patch keys it by `msg.sender`, the authenticated validator, as the final fix does. Powerloom sets
the flag after counting the vote; the patch sets it before the vote and the settlement transfer
(checks-effects-interactions), which gives the same result here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58812-validators-can-submit-multiple-attestations-to-maliciously-f.sol](patch/src/test/58812-validators-can-submit-multiple-attestations-to-maliciously-f.sol);
[test/58812-validators-can-submit-multiple-attestations-to-maliciously-f_patch.sol](test/58812-validators-can-submit-multiple-attestations-to-maliciously-f_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_validator_finalizes` (control, original code) | PASS: one validator casts 2 votes, the malicious root is finalized, 100 PLSET paid to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `E40`; replayed step by step: 1 vote, batch not finalized, 100 PLSET still in escrow |
| `test_patched_twoValidatorsFinalize` (consensus still works) | PASS: two validators finalize the honest root and the 100 PLSET is paid once; the same validator can attest the next epoch but cannot re-vote a different root |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed DataMarket. "Go to the fix" stops on the check that rejects the
validator's second attestation.

## PoC

```bash
cd 58812-validators-can-submit-multiple-attestations-to-maliciously-f_exp
forge test -vv
```

