# Aztec V1 Escape-Hatch Exploit — A Faulty Proof Circuit Accepted Withdrawals Without a Deposit

> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The three exploit transactions (ETH, DAI, renBTC) are reproduced as
> three separate fork tests against a local anvil snapshot.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [RollupProcessor](sources/RollupProcessor_737901/contracts_RollupProcessor.sol)
> and the proof acceptor [TurboVerifier](sources/TurboVerifier_48cb7b/contracts_verifier_TurboVerifier.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$2.2M — **1,158 ETH** + **150,000 DAI** + **0.46963295 renBTC** drained from the Aztec V1 rollup's pooled balances. renBTC tx [`0x9e1d6ab7…`](https://etherscan.io/tx/0x9e1d6ab7c20ae235409d7dd3a9cd47c04f07293585b3498b8beed82d6f6b03ca), ETH tx [`0xab306cd2…`](https://etherscan.io/tx/0xab306cd2184d23b6ba3e151b10b3b9a0b81f211cc16f4f3b0c79f0b17a59c2b5), DAI tx [`0x5c196c37…`](https://etherscan.io/tx/0x5c196c37a109d74c9797254287a0331f30e0daa637af241bd28fdc43774705c3) |
| **Vulnerable contract** | `RollupProcessor` — [`0x737901bea3eeb88459df9ef1BE8fF3Ae1B42A2ba`](https://etherscan.io/address/0x737901bea3eeb88459df9ef1BE8fF3Ae1B42A2ba#code) |
| **Proof acceptor** | `TurboVerifier` (Turbo-PLONK) — [`0x48Cb7BA00D087541dC8E2B3738f80fDd1FEe8Ce8`](https://etherscan.io/address/0x48cb7ba00d087541dc8e2b3738f80fdd1fee8ce8#code) |
| **Victim pool** | The rollup contract's own pooled deposits (ETH held directly; DAI `0x6B17…1d0F`; renBTC `0xEB4C…b27D`) |
| **Attacker EOA** | `0x6952d9246e9aFE8B887B2877225163436F78E97F` |
| **Attacker contract** | none — the attacker EOA calls `escapeHatch(...)` directly |
| **Attack tx hash** | renBTC [`0x9e1d6ab7c20ae235409d7dd3a9cd47c04f07293585b3498b8beed82d6f6b03ca`](https://etherscan.io/tx/0x9e1d6ab7c20ae235409d7dd3a9cd47c04f07293585b3498b8beed82d6f6b03ca) (+ ETH / DAI txs above) |
| **Chain / block / date** | Ethereum mainnet / blocks 25,339,093 (ETH), 25,339,168 (DAI), 25,339,171 (renBTC) / Jun 2026 |
| **Compiler / optimizer** | Solidity v0.6.10+commit.00c0fcaf, optimizer **enabled, 200 runs** (both `RollupProcessor` and `TurboVerifier`) |
| **Bug class** | Unsound zero-knowledge circuit: the rules behind the escape-hatch verification key let an attacker prove a withdrawal of money that they never owned. The verifier and the pairing check worked correctly |

---

## TL;DR

Aztec V1 (also called Aztec 2.0) is an old private rollup on Ethereum. Users deposited ETH and tokens in one contract. To withdraw, a user shows a
**zero-knowledge proof**: "I own this money in the rollup, and it hasn't been spent." The contract sees only the proof. It can't check the owner itself.

What a valid proof must contain is written down in a **circuit**. The contract has several circuits. One of them is for the *escape hatch*, an emergency exit that
everybody can use. **This circuit had a hole.** It accepted a withdrawal although there was no deposit for it.

1. The attacker made a proof that says: deposit 0, withdraw **1,158 ETH** to my address.
2. They called `escapeHatch(proof, "", "")` ([output.txt:177](output.txt)). The verifier checked the proof against the escape-hatch circuit and accepted it
   ([output.txt:291](output.txt)).
3. The contract sent the 1,158 ETH ([output.txt:297](output.txt)).
4. They did the same for **150,000 DAI** and **0.46963295 renBTC**.

The loss was about $2.2 million. Aztec Labs had given up all control over the contract in 2024, so nobody could stop it.

---

## Background — what Aztec V1 does

The balances of the users aren't stored in the contract. They exist as encrypted "notes" in a Merkle tree. The contract only knows the fingerprint of this tree, the `dataRoot`.
Each proof changes the old fingerprint into a new one.

There are two ways to send a proof:

| Function | Who may call | Circuit |
|---|---|---|
| `processRollup` | Registered operators with a signature | For blocks with many transactions |
| `escapeHatch` | **Everybody**, but only in certain blocks | Normally the escape-hatch circuit, for one transaction |

The escape hatch exists so that users can always get their money, even if the operator stops working. That everybody can call it is on purpose.

**How the circuit is chosen.** The second number in the proof is the rollup size. The verifier uses it to select the key, and each key belongs to one circuit:

```solidity
if (_keyId == 0) {
    vk = EscapeHatchVk.get_verification_key();     // size 0 = escape hatch circuit
} else if (_keyId == 1) {
    vk = Rollup1x1Vk.get_verification_key();
} ...
```
([VerificationKeys.sol:35-48](sources/TurboVerifier_48cb7b/contracts_verifier_keys_VerificationKeys.sol#L35-L48))

---

## The vulnerable code

### 1. The hole is in the circuit

The rules of a circuit aren't in the Solidity code. Only the key is there. So the error isn't visible in the contract.

Aztec Labs describes it in its [incident report](https://aztec-labs.com/blog/aztec-2-incident.html): the circuit isn't sound. A proof has to use the fingerprint of the note tree
in two places. In the most likely explanation, the circuit never compares them:

| Use of the fingerprint | Value from the attacker |
|---|---|
| "My note is in **this** tree" | A tree that the attacker invented. In it, they own 1,158 ETH |
| "The contract has **this** tree at the moment" | The real fingerprint from the contract |

Both statements are true on their own. But they are about two different trees.

> Aztec Labs writes that the exact way can't be proven from the public data. This explanation is their leading hypothesis. What is certain: the proof says "deposit 0, withdraw 1,158 ETH",
> and the notes in it are invented.

### 2. The contract checks only what it can see

```solidity
require(oldDataRoot == dataRoot, 'Rollup Processor: INCORRECT_DATA_ROOT');
require(oldNullRoot == nullRoot, 'Rollup Processor: INCORRECT_NULL_ROOT');
require(oldRootRoot == rootRoot, 'Rollup Processor: INCORRECT_ROOT_ROOT');
require(nums[0] == nextRollupId, 'Rollup Processor: ID_NOT_SEQUENTIAL');
```
([RollupProcessor.sol:524-527](sources/RollupProcessor_737901/contracts_RollupProcessor.sol#L524-L527))

The proof used the real fingerprint here, so these checks passed.

### 3. After the proof, the contract pays

```solidity
if (publicOutput > 0) {
    address outputOwner;
    assembly {
        outputOwner := mload(add(proofDataPtr, 0x160))
    }
    withdraw(publicOutput, outputOwner, assetId);
}
```
([RollupProcessor.sol:611-617](sources/RollupProcessor_737901/contracts_RollupProcessor.sol#L611-L617))

Amount and receiver come from the proof. This is normal for a rollup: a correct proof *is* the permission.

---

## Root cause — why it was possible

**The escape-hatch circuit accepted a false statement.** Its rules didn't force the money to come from a real note. The verifier did its job: it confirmed that the proof follows the
rules. The rules were wrong.

Two things are often named as the cause, but they aren't:

- **"Everybody can call `escapeHatch`."** This is its purpose. A valid proof is the protection, not the caller. With a correct circuit, an open escape hatch is safe.
- **"The contract doesn't compare withdrawals with deposits."** This is true, but a comparison of the totals wouldn't have helped. The contract held 1,158.76 ETH that other users had deposited
  and not yet withdrawn. A withdrawal of 1,158 ETH stays below this. The contract can't know *whose* money it is, because the balances are private. Only the circuit can check that.

A limit for each withdrawal or a waiting time could have made the loss smaller. But that would be a second line of defense and not a repair.

---

## Preconditions

- A proof with rollup size 0, so that the faulty circuit is used.
- The block must be in the open time window: the last 240 of each 4,800 blocks ([:168-181](sources/RollupProcessor_737901/contracts_RollupProcessor.sol#L168-L181)).
- The proof must fit the current state: the right fingerprints and the next rollup number.
- No money is needed, only gas. The attacker had 0.13 ETH.

---

## Attack walkthrough (with on-chain numbers from the trace)

Each theft was its own transaction. The PoC has one test for each.

| # | Rollup number | Call | Proof accepted | Payment |
|---|---:|---|---|---|
| 1 | 4487 | [:177](output.txt) | [:291](output.txt) | **1,158 ETH** ([:297](output.txt)) |
| 2 | 4488 | [:20](output.txt) | [:135](output.txt) | **150,000 DAI** ([:140-141](output.txt)) |
| 3 | 4489 | [:330](output.txt) | [:444](output.txt) | **0.46963295 renBTC** ([:450-452](output.txt)) |

### What is in the first proof

The proof is a list of 32-byte words. The first ones aren't secret and can be read in [the test](test/AztecEscapeHatch_exp.sol):

| Word | Meaning | Value |
|---:|---|---|
| 0 | Rollup number | `0x1187` = 4487 |
| 1 | **Rollup size** | **0 = escape hatch circuit** |
| 3 | Fingerprint of the current tree | The same as in the contract |
| 15 | Deposit | **0** |
| 16 | Withdrawal | `0x3ec67a70a72e580000` = **1,158 ETH** |
| 17 | Token | 0 = ETH |
| 25 | Receiver | The attacker's address |

### Profit / loss accounting

| Token | Before in the contract | Stolen |
|---|---:|---:|
| ETH | 1,158.7598 | 1,158 |
| DAI | | 150,000 |
| renBTC | 0.46963295 (all of it) | 0.46963295 |

About 14 hours later, somebody else took the remaining 0.76 ETH. They used the operator function, because a well-known test account was registered as an operator (source: the report of Aztec Labs).

---

## Diagrams

### Sequence of one escapeHatch theft

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant R as Rollup contract
    participant V as Verifier

    A->>A: invent a tree with 1,158 ETH<br/>and make a proof for it
    A->>R: escapeHatch(proof)
    R->>R: Fingerprint = current one? Yes
    R->>V: check with the key for size 0
    Note over V: The proof follows the rules.<br/>But the rules have a hole
    V-->>R: accepted
    R-->>A: 1,158 ETH
```

### Two trees in one proof

```mermaid
flowchart TD
    P["The attacker's proof"] --> M["Statement 1:<br/>my note is in tree A"]
    P --> S["Statement 2:<br/>the contract has tree B"]
    M --> F["Tree A is invented.<br/>The attacker owns 1,158 ETH in it"]
    S --> T["Tree B is the real one"]
    F --> Q{"Are A and B the same?"}
    T --> Q
    Q -- "the circuit doesn't ask" --> X(["Withdrawal accepted"])
    Q -- "a correct circuit asks" --> N(["No valid proof is possible"])
    style F fill:#ffcdd2,stroke:#c62828
    style X fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style N fill:#c8e6c9,stroke:#2e7d32
```

*(This is the leading hypothesis of Aztec Labs.)*

### Who checks what?

```mermaid
flowchart LR
    C["Contract<br/>state fits, number is next"] --> V["Verifier<br/>proof follows the rules"]
    V --> K["Circuit<br/>the rules themselves"]
    K --> B(["Here was the error:<br/>money without a deposit is allowed"])
    style K fill:#ffcdd2,stroke:#c62828
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **Rollup size 0:** selects the escape-hatch circuit. With any other size, another key is used, and this proof would be rejected.
- **1,158 ETH:** almost all the ETH in the contract (1,158.7598).
- **Empty signatures (`""`):** a signature is only needed for deposits. This proof has none.
- **Three blocks (25,339,093, 25,339,168 and 25,339,171):** each proof needs the state that the last one created. So they had to be sent one after the other.

---

## Remediation

1. **Correct the circuit:** both uses of the fingerprint must be connected. As long as this isn't done, don't accept proofs of this circuit. That is the fix below.
2. **Test circuits with false statements.** Try to make a proof for money that doesn't exist. Normal tests only show that correct proofs are accepted.
3. **Have the circuits audited**, too. An audit of the Solidity code can't find this error, because the contract contains only the key.
4. **Limit the damage:** a maximum per withdrawal and a waiting time for large amounts give time to react.
5. **Close old contracts properly.** This one held $2.2 million, and nobody could pause it anymore.

---

## Fix

**Stop accepting rollup-size-0 proofs from the unsound escape hatch circuit.** A rollup size of 0
in the proof header is what makes the `TurboVerifier` check a proof against the standalone escape
hatch circuit's key (`EscapeHatchVk`, key id 0). `validateMerkleRoots()` now rejects that size
before the verifier is called. Nothing else changes: no storage, no interface, and `escapeHatch()`
stays open to anyone in its block window for proofs from the regular rollup circuits (sizes 1, 2,
4, 32, 64, 128).

```diff
         ) = decodeProof(proofData, numberOfAssets);
 
-        // Escape hatch denominated by a rollup size of 0, which means inserting 2 new entries.
-        nums[3] = nums[1] == 0 ? 1 : nums[1];
+        // Rollup size 0 selects the standalone escape hatch circuit (EscapeHatchVk), which is unsound. Reject it.
+        require(nums[1] != 0, 'Rollup Processor: ESCAPE_HATCH_CIRCUIT_DISABLED');
+        nums[3] = nums[1];
 
         // Ensure we are inserting at the next subtree boundary.
         uint256 toInsert = nums[3].mul(2);
```

**Why it stops the exploit.** All three attack proofs declare rollup size 0 (the second word of
`proofData`), so the verifier checked them against `EscapeHatchVk`. Aztec Labs traced the theft to
the circuit behind that key: it uses `old_data_root` twice, once as the root for note membership
and once as the public input the contract compares with `dataRoot`, and never checks that the two
agree (Aztec Labs calls this its leading hypothesis). The attacker could prove ownership of notes in a
fabricated tree while presenting the real on-chain root, so a proof with deposit 0 and withdrawal
1,158 ETH verified. With the patch the
ETH-leg call reverts with `ESCAPE_HATCH_CIRCUIT_DISABLED` before the verifier runs. No roots are
committed, `nextRollupId` stays 4487, and the rollup keeps its 1,158.7598 ETH.

**Provenance.** From Aztec Labs' incident report
([Aztec 2.0 Rollup Incident](https://aztec-labs.com/blog/aztec-2-incident.html)), which puts the
root cause in the escape hatch circuit behind the verifier's escape-hatch key, not in the verifier
itself. Aztec shipped no code fix: the contract is immutable and admin control was renounced in
April 2024. The code change is ours and follows Aztec's own removal of that circuit in
aztec-connect PR #402
([commit 8c3953a](https://github.com/AztecProtocol/aztec-connect/commit/8c3953a4d79e3130508389ff4a55a5dfd2fb3c49)).
That commit deleted `EscapeHatchVk` from `VerificationKeys` (key id 0 then fails with
`UNKNOWN_KEY_ID`) and dropped the size-0 special case in `RollupProcessor`. It was never deployed to
this V1 contract. `VerificationKeys` is a separately linked library that the Playground has no
source for, so the patch enforces the same rule in `RollupProcessor` with an explicit `require`.
The fix does not add on-chain accounting: the ETH paid out was pooled ETH that existed, so a
comparison of deposits and withdrawals would not have stopped the attack.

**Verified with Foundry.** The patched source
([patch/src/contracts/RollupProcessor.sol](patch/src/contracts/RollupProcessor.sol)) is compiled
with the on-chain compiler settings, immutables carried over, and etched over the live
`RollupProcessor` at the ETH-leg block
([patch/runtime/](patch/runtime/0x737901bea3eeb88459df9ef1be8ff3ae1b42a2ba.hex)).
[test/AztecEscapeHatch_patch.sol](test/AztecEscapeHatch_patch.sol) runs the same proof against
both versions:

```bash
_shared/run_poc.sh 2026-06-AztecEscapeHatch_exp --match-path test/AztecEscapeHatch_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_escapeHatchDrainsEth` (control, original code) | PASS: attacker +1,158 ETH, rollup −1,158 ETH, `nextRollupId` 4487 → 4488 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ESCAPE_HATCH_CIRCUIT_DISABLED`; rollup stays at 1,158.7598 ETH, attacker +0, `nextRollupId` and `dataRoot` unchanged |
| `test_patched_escapeHatchStillVerifiesRollupCircuitProofs` (functionality) | PASS: the same proof relabelled as rollup size 1 passes the header checks and reaches the verifier, which rejects it (`proof verification failed`) because it is not a valid 1-tx rollup proof |
| `test_patched_escapeHatchWindowUnchanged` (functionality) | PASS: the hatch is closed at the start of each 4,800-block cycle and open again from block 4,560 of the cycle, as before |

Only the ETH leg can run here: the local snapshot holds block 25,339,093, so the DAI and renBTC
tests fail at `createSelectFork` with or without the patch.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the `require` in
`validateMerkleRoots()` where the size-0 proof is turned away.

---

## How to reproduce

The PoC runs **offline** against a local anvil snapshot (`anvil_state.json` in this folder). The fork URL
in the test is `http://127.0.0.1:8545` resolved via the `mainnet` alias; the shared harness boots anvil
from the saved state, so no public archive RPC is contacted. `foundry.toml` sets `evm_version = 'cancun'`.

```bash
_shared/run_poc.sh 2026-06-AztecEscapeHatch_exp --mt testExploit -vvvvv
```

(The suite exposes three exploit tests — `testExploit_ETH`, `testExploit_DAI`, `testExploit_renBTC`;
run them with `--mt 'testExploit_'` to execute all three.)

- Each test calls `vm.createSelectFork("http://127.0.0.1:8545", <block>)` at the ETH/DAI/renBTC attack
  blocks, then `vm.prank(ATTACKER)` and `escapeHatch(proofData, "", "")`.
- Result: all three tests pass; each logs its profit via `log_named_decimal_uint`.

Expected tail (from [output.txt](output.txt)):

```
[PASS] testExploit_DAI() (gas: 449169)
Logs:
  DAI profit: 150000.000000000000000000

[PASS] testExploit_ETH() (gas: 417550)
Logs:
  ETH profit: 1158.000000000000000000

[PASS] testExploit_renBTC() (gas: 453621)
  renBTC profit: 0.46963295

Suite result: ok. 3 passed; 0 failed; 0 skipped; finished in 10.90s (26.30s CPU time)
Ran 1 test suite in 11.44s (10.90s CPU time): 3 tests passed, 0 failed, 0 skipped (3 total tests)
```

---

*Reference: Aztec V1 escape-hatch unbacked-withdrawal exploit — verified vulnerable source at
https://etherscan.io/address/0x737901bea3eeb88459df9ef1be8ff3ae1b42a2ba#code (Ethereum mainnet, Jun 2026,
~$2.2M).*


## References

- https://x.com/CertiKAlert/status/2112365999764975923 (@CertiKAlert secondary analysis)
