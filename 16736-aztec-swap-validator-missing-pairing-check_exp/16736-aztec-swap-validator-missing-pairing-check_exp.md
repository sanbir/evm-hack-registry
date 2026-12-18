# AZTEC Swap validator: missing elliptic-curve pairing check

The AZTEC `Swap` validator verifies a confidential swap zero-knowledge proof but
**omits the elliptic-curve pairing check** (`validatePairing`). The pairing is
the only step that binds the note commitments to the protocol's trusted setup —
without it the validator accepts a proof on Fiat–Shamir consistency alone, so an
attacker can submit **fabricated notes committing to any value they choose** and
have them admitted to the note registry as spendable notes.

- Real repo: [`AztecProtocol/aztec-v1`](https://github.com/AztecProtocol/aztec-v1)
- Vulnerable validator: `packages/protocol/contracts/ACE/validators/swap/Swap.sol`
- The current repo `Swap.sol` performs the pairing check (`validatePairing(0x84)`
  at line 225); the vendored `src/Swap.sol` is the historical version **without**
  it. `src/SwapFixed.sol` is the real hardened source (pairing + accumulator
  binding restored). Both are the real audited AZTEC source, unmodified.

## Root cause

An AZTEC note is a pair of bn128 points `(gamma, sigma)` with
`sigma = gamma^k * h^a`, where `k` is the confidential value and `gamma` is
supposed to be a **trusted-setup** point. A balanced-proof validator must check:

1. each commitment is on-curve and `k`, `a` are in range — `validateCommitment`;
2. the Fiat–Shamir challenge reconstructs — `keccak256(sender || commitments || B_i) == challenge`;
3. **the pairing** `e(sigma_acc, t2) * e(gamma_acc, g2) == 1` — `validatePairing`.

The vulnerable `Swap` performs (1) and (2) but **not (3)** (and not the
accumulator scaling that feeds it). Checks (1) and (2) are fully attacker-
satisfiable: the prover chooses the blinding factors, so any set of on-curve
points with a self-consistent challenge passes. Only the pairing ties `sigma`
and `gamma` to the trusted setup and enforces value conservation. Its absence
means fabricated notes — never issued by a real mint/deposit — are accepted.

## The exploit (built entirely on-chain, real bn128 precompiles)

The PoC constructs a forged Swap transcript inside the exploit contract:

1. Pick four notes with attacker-chosen values `k = [100, 1e18, 100, 1e18]`
   (the challenge check forces `k[2]=k[0]`, `k[3]=k[1]` — the swap match).
2. For each note compute `sigma_i = G^{k_i} * H^{a_i}` using **the plain
   generator `G = (1,2)`**, not a trusted-setup point (precompiles `0x07`/`0x06`).
3. Compute blinding-factor commitments `T_i = G^{kap_i} * H^{alp_i}` (these equal
   the verifier's recomputed `B_i` by construction).
4. Compute the challenge `c = keccak256(sender || (gamma_i,sigma_i) || B_i) mod r`
   — byte-for-byte the way `Swap.validateSwap` hashes it.
5. Set the responses `kbar_i = kap_i + c*k_i`, `abar_i = alp_i + c*a_i (mod r)`
   and assemble the AZTEC `proofData` (header, four notes, four owners, and a
   verbatim real metadata tail so `SwapABIEncoder` emits cleanly).

Submitting this proof:

- **`Swap` (vulnerable) ACCEPTS it** and returns `proofOutputs` containing the
  attacker's fabricated output notes (`note[1]` worth `1e18`, `note[2]` worth
  `100`). The PoC asserts the exact compressed `sigma` coordinates of the forged
  output notes are present in the validator's output — i.e. they would be written
  to the note registry as spendable notes created from nothing.
- **`SwapFixed` (hardened) REJECTS the identical proof** — its restored pairing /
  accumulator binding detects that the notes are not trusted-setup commitments.

No synthetic validator is used: both `Swap` and `SwapFixed` are the real audited
AZTEC contracts. The forged proof is a real, transparently-constructed witness
(the finding is the missing check, demonstrated by input that must fail but is
accepted).

```mermaid
sequenceDiagram
    participant Atk as Attacker
    participant Swap as Swap (vulnerable, real)
    participant Fix as SwapFixed (hardened, real)
    Atk->>Atk: fabricate 4 notes over G<br/>sigma_i = G^k_i * H^a_i (attacker k)
    Atk->>Atk: challenge = keccak(sender||commitments||B_i) mod r
    Atk->>Swap: validateSwap(forgedProof, crs)
    Swap->>Swap: on-curve + challenge OK<br/>NO pairing check
    Swap-->>Atk: proofOutputs (fabricated notes admitted)
    Atk->>Fix: validateSwap(same forgedProof, crs)
    Fix->>Fix: pairing check on notes
    Fix-->>Atk: REVERT (forgery rejected)
```

## Impact

A forged confidential-swap proof is validated, so attacker-fabricated output
notes (committing to arbitrary value) enter the note registry as legitimate,
spendable notes. Once in the registry they can be spent through any Join-Split
protocol, minting value from nothing. Severity: **High**.

## Mitigation

Add the elliptic-curve pairing verification (`validatePairing`) to the `Swap`
validator, matching the other balanced-proof validators — as done in the current
`Swap.sol` (see `src/SwapFixed.sol`).

## Fix

**Add the elliptic-curve pairing check to the Swap validator.** The `Swap` loop now scales
every note after the first by a hash-derived `x_j`, folds the notes into a sigma and a gamma
accumulator, and the proof ends with `validatePairing(0x84)`, which requires
`e(sigma_acc, g2) * e(gamma_acc, t2) == 1` for the trusted setup's `t2` from the `crs`
argument. Nothing else changes: the function selector handling, the calldata layout, the
challenge check, `SwapABIEncoder` and the `Exploit` are as before. This is the fix AZTEC
shipped in [aztec-v1 commit e9ddc568](https://github.com/AztecProtocol/aztec-v1/commit/e9ddc568c180f2c6f03c33993f3111abd57571c9)
("re-add pairing check to swap validator"), applied verbatim.

```diff
 
                     // Check this commitment is well formed
                     validateCommitment(noteIndex, k, a)
+
+                    // Set k = kx_j, a = ax_j, c = cx_j, where j = note index
+                    if gt(i, 0) {
+                        let x := mod(mload(0x00), gen_order)
+                        k := mulmod(k, x, gen_order)
+                        a := mulmod(a, x, gen_order)
+                        c := mulmod(challenge, x, gen_order)
 
+                        // calculate x_{j+1}
+                        mstore(0x00, keccak256(0x00, 0x20))
+                    } 
+
                     // Calculate the G1 element \gamma_i^{k}h^{a}\sigma_i^{-c} = B_i
                     // Memory map:
                     // 0x20: \gamma_iX
                     // Store resulting point B at memory index b
                     result := and(result, staticcall(gas, 6, 0x160, 0x80, b, 0x40))
 
+                    if eq(i, 0) { // m = 0
+                        mstore(0x260, mload(0x20)) //  gamma_iX
+                        mstore(0x280, mload(0x40)) // gamma_iY
+                        mstore(0x1e0, mload(0xe0)) // sigma_iX
+                        mstore(
+                            0x200,
+                            sub(0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47, mload(0x100))
+                            )
+                    }
 
+                    // If i > 0 (i.e. all notes other than the first)
+                    // then we add \sigma^{-c} and \sigma_{acc} and store result at \sigma_{acc} (0x1e0:0x200)
+                    // we then calculate \gamma^{cx} and add into \gamma_{acc}
+                    if gt(i, 0) {
+                        mstore(0x60, c)
+
+                        result := and(
+                            result,
+                            and(
+                                and(
+                                    staticcall(gas, 6, 0x1a0, 0x80, 0x1e0, 0x40), // \sigma_i^{-cx_{i-m-1}}
+                                    staticcall(gas, 6, 0x220, 0x80, 0x260, 0x40) // \gamma_i^{cx_{i-m-1}}
+                                ),
+                                staticcall(gas, 7, 0x20, 0x60, 0x220, 0x40) // \gamma_i^k
+                            )
+                        )
+                    }
+
+
                     // throw transaction if any calls to precompiled contracts failed
                     if iszero(result) { mstore(0x00, 400) revert(0x00, 0x20) }
                     b := add(b, 0x40) // increase B pointer by 2 words
                 }
-                // Both bid notes already exist in their revelant AZTEC note registries - so can inductively
-                // infer that the ask notes are in the required range
-                // Therefore, don't need a range proof
+                
+                validatePairing(0x84)
 
+
                 /*
                 ////////////////////  RECONSTRUCT INITIAL CHALLENGE AND VERIFY A MATCH  ////////////////////////////////
                 */
 
                     // No! Bad! No soup for you!
                     mstore(0x00, 404)
+                    revert(0x00, 0x20)
+                }
+            }
+
+             /**        
+             * @dev evaluate if e(P1, t2) . e(P2, g2) == 0.
+             * @notice we don't hard-code t2 so that contracts that call this library can use
+             * different trusted setups.
+             **/
+            function validatePairing(t2) {
+                let field_order := 0x30644e72e131a029b85045b68181585d97816a916871ca8d3c208c16d87cfd47
+                let t2_x_1 := calldataload(t2)
+                let t2_x_2 := calldataload(add(t2, 0x20))
+                let t2_y_1 := calldataload(add(t2, 0x40))
+                let t2_y_2 := calldataload(add(t2, 0x60))
+
+                // check provided setup pubkey is not zero or g2
+                if or(or(or(or(or(or(or(
+                    iszero(t2_x_1),
+                    iszero(t2_x_2)),
+                    iszero(t2_y_1)),
+                    iszero(t2_y_2)),
+                    eq(t2_x_1, 0x1800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed)),
+                    eq(t2_x_2, 0x198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c2)),
+                    eq(t2_y_1, 0x12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa)),
+                    eq(t2_y_2, 0x90689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b))
+                {
+                    mstore(0x00, 400)
+                    revert(0x00, 0x20)
+                }
+
+                // store coords in memory
+                // indices are a bit off, scipr lab's libff limb ordering (c0, c1) is opposite
+                // to what precompile expects
+                // We can overwrite the memory we used previously as this function is called at the
+                // end of the validation routine.
+                mstore(0x20, mload(0x1e0)) // sigma accumulator x
+                mstore(0x40, mload(0x200)) // sigma accumulator y
+                mstore(0x80, 0x1800deef121f1e76426a00665e5c4479674322d4f75edadd46debd5cd992f6ed)
+                mstore(0x60, 0x198e9393920d483a7260bfb731fb5d25f1aa493335a9e71297e485b7aef312c2)
+                mstore(0xc0, 0x12c85ea5db8c6deb4aab71808dcb408fe3d1e7690c43d37b4ce6cc0166fa7daa)
+                mstore(0xa0, 0x90689d0585ff075ec9e99ad690c3395bc4b313370b38ef355acdadcd122975b)
+                mstore(0xe0, mload(0x260)) // gamma accumulator x
+                mstore(0x100, mload(0x280)) // gamma accumulator y
+                mstore(0x140, t2_x_1)
+                mstore(0x120, t2_x_2)
+                mstore(0x180, t2_y_1)
+                mstore(0x160, t2_y_2)
+
+                let success := staticcall(gas, 8, 0x20, 0x180, 0x20, 0x20)
+
+                if or(iszero(success), iszero(mload(0x20))) {
+                    mstore(0x00, 400)
                     revert(0x00, 0x20)
                 }
             }
```

**Why it stops the exploit.** The forged notes pass the commitment checks (every point is
on the curve) and their Fiat–Shamir challenge is self-consistent, which is all the vulnerable
`Swap` checked. They are built on the plain generator `G`, so `sigma_i` is not `gamma_i^y` for
the setup's secret `y`. In the patched run the pairing precompile returns 0, `Swap` reverts with
AZTEC error 400 (the pairing runs before the challenge comparison) and returns no
`proofOutputs`. `Exploit.run()` then reverts on its own `require(ok, "vulnerable Swap rejected
the forged proof")`: neither forged output note (`1e18` and `100`) is returned for the note
registry. An attacker who adapts the forgery to the new transcript (blinding factors scaled
by `x_j`, so the challenge matches) still fails the pairing with error 400.

**Provenance.** Trail of Bits recommended validating Swap output notes with the same pairing
check as the other Join-Split validators. AZTEC re-added it in commit
[e9ddc568](https://github.com/AztecProtocol/aztec-v1/commit/e9ddc568c180f2c6f03c33993f3111abd57571c9)
(2019-09-13); its parent is the vulnerable `Swap.sol` vendored here. The patched `Swap` is
the same code as the file's `SwapFixed` (and `src/SwapFixed.sol`), which matches that commit.
A later commit, [be6539f6](https://github.com/AztecProtocol/aztec-v1/commit/be6539f687a8ca28431ad6ce193325384072a7af)
("rework swap x computation"), changed how `x_j` is derived (powers of one hash instead of a
hash chain); the current `Swap.sol` has that version. It is not part of this fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16736-aztec-swap-validator-missing-pairing-check.sol](patch/src/test/16736-aztec-swap-validator-missing-pairing-check.sol);
[test/16736-aztec-swap-validator-missing-pairing-check_patch.sol](test/16736-aztec-swap-validator-missing-pairing-check_patch.sol)
runs the same `Exploit` and proof builder against it. The honest-swap test uses a test trusted
setup with a known secret `y` (`t2 = y·g2`, computed off-chain), which the validator allows:
it takes `t2` as an argument so callers can use different setups.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_accepts_forged_notes` (control, original code) | PASS: the original `Swap` accepts the forged proof and returns both fabricated output notes |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `Exploit.run()` reverts with `vulnerable Swap rejected the forged proof`, `forgedNotesAdmitted` stays false; the patched `Swap` given the same proof reverts with error 400 |
| `test_patched_adaptedForgeryRejectedByPairing` | PASS: forged notes with blinding factors scaled by `x_j` (challenge matches) revert with error 400 |
| `test_patched_honestSwapAccepted` (functionality) | PASS: four trusted-setup notes (`sigma = gamma^y = gamma^k·h^a`) are accepted and both output notes are returned; the same proof under AZTEC's `t2` is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed validator. "Go to the fix" stops on the pairing result check in
`validatePairing`, where `Swap` reverts with error 400.

## Reproduce

```bash
cd 16736-aztec-swap-validator-missing-pairing-check_exp
../_shared/run-poc/run_poc.sh 16736-aztec-swap-validator-missing-pairing-check_exp -vvvvv
```

Both tests pass: `test_vulnerable_accepts_forged_notes` (the forgery is admitted)
and `test_fixed_rejects_forged_notes` (the hardened validator rejects it).

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16736-missing-elliptic-curve-pairing-check-in-the-swap-validator-t.md -->
