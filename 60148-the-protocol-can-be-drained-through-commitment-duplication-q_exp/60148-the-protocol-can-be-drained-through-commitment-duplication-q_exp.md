# Hinkal: moving a nullifier into tokenIds duplicates a 1,000,001 USDC note

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/60148-the-protocol-can-be-drained-through-commitment-duplication-q.md -->
<!-- date: 2024-06 -->


`formBasicInput` appends `tokenIds` and then `inputNullifiers`. A transfer proof whose public input is the single nullifier `7` still verifies if that nullifier is placed in `tokenIds` and `inputNullifiers` is empty. `insertNullifiers` then writes nothing. Alice's old 1,000,001 USDC commitment stays spendable next to a new 1,000,000 USDC commitment. She withdraws both. The pool also held another depositor's 1,000,000 USDC, so she leaves with 2,000,001.

```solidity
require(verifyProof(input), "proof");
insertNullifiers(inputNullifiers); // empty, so nullifier 7 is not spent
commitments[newNullifiers[i]] = Commitment(newOwners[i], newAmounts[i], false); // @> VULN
```

## Diagrams

```mermaid
flowchart TD
    A["Another depositor locks 1,000,000 USDC"] --> B["Alice deposits 1,000,001 USDC as nullifier 7"]
    B --> C["Alice resubmits the proof with 7 in tokenIds and no input nullifiers"]
    C --> D["The concatenated input still matches the proof"]
    D --> E["No nullifier is inserted and a new 1,000,000 note is added"]
    E --> F["Alice withdraws 2,000,001 USDC"]
```

## Impact

Alice's balance is 2,000,001 USDC after a 1,000,001 deposit. The extra 1,000,000 is the other depositor's USDC. The pool is empty and Bob's 1 USDC note is unbacked. The fixed path requires the verified input itself to be the nullifier list, so the swapped call reverts and the other 1,000,000 USDC stays in the contract.

## PoC

```bash
cd 60148-the-protocol-can-be-drained-through-commitment-duplication-q_exp
forge test -vv
```

## Fix

**Require the verified proof input to be exactly the list of input nullifiers.** `transact()`
gains one check after `verifyProof`: `inputNullifiers.length == input.length`, so every slot of
the verified input must come from `inputNullifiers` and is then spent by `insertNullifiers`. It
replaces a comment line; storage layout, interface and line numbers are unchanged. This is the
PoC's version of the fix Hinkal shipped for this finding, a dimensions check on the circuit data.

```diff
     ) external {
         uint256[] memory input = formBasicInput(tokenIds, inputNullifiers);
         require(verifyProof(input), "proof");
-        // empty inputNullifiers inserts nothing, so the old note stays spendable
+        require(inputNullifiers.length == input.length, "dimensions"); // FIX: every verified input slot must be a nullifier that gets inserted
         insertNullifiers(inputNullifiers);
         for (uint256 i; i < newNullifiers.length; i++) {
             commitments[newNullifiers[i]] = Commitment(newOwners[i], newAmounts[i], false); // @> VULN:
```

**Why it stops the exploit.** The attack keeps the proof's input `[7]` but moves the nullifier
from `inputNullifiers` into `tokenIds`, so `verifyProof` passes while nothing is nullified. With
the fix the call has a 1-slot input and 0 input nullifiers, and `transact` reverts with
`dimensions` before any commitment is written. No 1,000,000 USDC note is created for Alice, she can
only withdraw her own 1,000,001 USDC, and the other depositor's 1,000,000 USDC stays in the pool.

**Provenance.** Quantstamp's recommendation: require that the `circomData` object is properly
constructed and validate `dimensions` against it
([report](https://certificate.quantstamp.com/full/hinkal-protocol/66b9b783-8b42-4a4e-89ed-3ef2a2df5958/index.html)).
Hinkal marked the finding Fixed (commits `ce73084`, `95bb18d`, `7a13bf4`: "Validated Dimensions
against Circom Data"); its `HinkalHelper.dimensionsCheck` requires the circuit-data array lengths
to equal the circuit's dimensions (tokens, nullifiers per input, outputs), as described in the
[Hinkal docs](https://hinkal-team.gitbook.io/hinkal/protocol/evm-tron-smart-contracts/hinkalhelper.md).
The fix commits are not public. The PoC has one transfer circuit whose public input is
nullifiers only, with no token-id slots, so that dimensions check reduces to the single
`require` above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/60148-the-protocol-can-be-drained-through-commitment-duplication-q.sol](patch/src/test/60148-the-protocol-can-be-drained-through-commitment-duplication-q.sol);
[test/60148-the-protocol-can-be-drained-through-commitment-duplication-q_patch.sol](test/60148-the-protocol-can-be-drained-through-commitment-duplication-q_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraws_victim_million` (control, original code) | PASS: Alice withdraws 2,000,001 USDC after depositing 1,000,001; the pool is empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `dimensions`; on a funded pool the swapped `transact` reverts, note 8 does not exist, Alice gets back 1,000,001 and the pool keeps 1,000,000 |
| `test_patched_honestTransferStillWorks` (functionality) | PASS: the honest transfer nullifies note 7, Alice withdraws her 1,000,000 note and Bob his 1 USDC; reusing note 7 or the proof reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the new check in `transact`,
which reverts the swapped call.
