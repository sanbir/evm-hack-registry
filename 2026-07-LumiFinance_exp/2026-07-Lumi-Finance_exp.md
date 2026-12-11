# Lumi Finance (Sodium ERC-4337 account) — Signature-Bypass Drain

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/access-control/broken-logic · vuln/input-validation/missing

> **Reproduction:** the PoC compiles & runs offline in an isolated Foundry project at
> [this project folder](.); full verbose trace in [output.txt](output.txt). The test
> [`test/LumiFinance_exp.sol`](test/LumiFinance_exp.sol) forks Arbitrum One at block
> `483389833` (the block before attack tx1) and replays the two **real** attacker
> transactions in order against the exact pre-attack fork state — no attack logic is
> reconstructed. Run it offline with `_shared/run_poc.sh 2026-07-LumiFinance_exp -vvvvv`.

## Key info

| | |
|---|---|
| **Loss** | Multi-asset drain across ~50 Sodium smart accounts (≈ $264k reported). This fork replay measures **44,444.42 LUA + 61,512.09 LUAUSD + 1.6018 ETH** credited to the attacker EOA, plus USDC / USDC.e / USD₮0 forwarded to the attack contract |
| **Vulnerable contract** | Sodium ERC-4337 v0.6 account implementation (verified) — [`0xb5BC…6b8b`](https://arbiscan.io/address/0xb5BC46dF04dEe31D219E7664122e29EEd9506b8b#code); operations routed through EntryPoint v0.6 [`0x5FF1…2789`](https://arbiscan.io/address/0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789) |
| **Attacker EOA** | [`0xCe1a…8d88`](https://arbiscan.io/address/0xCe1a3BB0b98D0D90C7Dd0620Ab86C9A771888d88) |
| **Attack contract** | [`0x5636…E8a1`](https://arbiscan.io/address/0x56362412AE17cac443AAFBAb4289946Ad958E8a1) (unverified, on-chain) |
| **Attack tx** | approvals [`0x6306…6604`](https://arbiscan.io/tx/0x630654fb1c8914405cf81bb02f091b049f19403a152f624f7b8a00c7724c6604) (block 483,389,834); drain [`0x1cdb…b9f0`](https://arbiscan.io/tx/0x1cdba4c3f9c925e6d03ce8d07965a7521ee4e7258f6c5eeae8a7998886c2b9f0) (block 483,390,113) |
| **Chain / block / date** | Arbitrum One (chainId 42161) / fork block 483,389,833 / 2026-07-13 |
| **Compiler** | Sodium account implementation verified on Arbiscan (`0xb5BC…6b8b`); attacker contract `0x5636…E8a1` is unverified |
| **Bug class** | ERC-4337 v0.6 `_validateSignature` reads a 20-byte `signer` straight from the attacker-controlled signature blob and passes it to `SignatureChecker.isValidSignatureNow`; ECDSA recovery fails soft, so validation falls back to an ERC-1271 `staticcall` into the attacker's own contract (which returns magic value `0x1626ba7e`). The UserOp is never bound to the account owner, so the attacker validates arbitrary UserOps against every Sodium account |

## TL;DR

Sodium is Lumi Finance's ERC-4337 v0.6 smart-account wallet, and its owner check is forgeable: it trusts a `signer` address taken from the attacker-supplied UserOperation signature, then a soft ECDSA failure falls through to an ERC-1271 `staticcall` into that attacker contract.

Because the attacker sets `signer` to a contract they control — one that returns the ERC-1271 magic value `0x1626ba7e` for any input — the wallet accepts arbitrary UserOps as owner-authorized. The attacker pushed UserOps making ~50 victim Sodium accounts `approve()` them for max allowance (tx1), then `transferFrom`-drained every account (tx2), taking LUA, LUAUSD, USDC, USDC.e, USD₮0 and native ETH.

## Addresses

| Role | Address |
|------|---------|
| Attacker EOA | `0xCe1a3BB0b98D0D90C7Dd0620Ab86C9A771888d88` |
| Attacker contract (unverified, on-chain) | `0x56362412AE17cac443AAFBAb4289946Ad958E8a1` |
| Sodium account impl (vulnerable, verified) | `0xb5BC46dF04dEe31D219E7664122e29EEd9506b8b` |
| EntryPoint v0.6 | `0x5FF137D4b0FDCD49DcA30c7CF57E578a026d2789` |
| Example victim accounts | `0x0209d8FCB0C36399EB49E018a245C55fd37D16BD`, `0xa57A32726eba2A57102d82e0859e373bc9e03e72` (~50 victims total in tx2) |

### Drained tokens

| Token | Address | EOA gain in replay |
|-------|---------|--------------------|
| LUA (`TOK_c3aBC`) | `0xc3aBC47863524ced8DAf3ef98d74dd881E131C38` | **44,444.4152 LUA** |
| LUAUSD (`TOK_1DD6b`) | `0x1DD6b5F9281c6B4f043c02A83a46c2772024636c` | **61,512.0872 LUAUSD** |
| USD₮0 | `0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9` | drained to attack contract |
| USDC (native) | `0xaf88d065e77c8cC2239327C5EDb3A432268e5831` | drained to attack contract |
| USDC.e | `0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8` | drained to attack contract |
| native ETH | — | **1.6018 ETH** |

## Attack transactions

- **tx1** (`0x630654fb1c8914405cf81bb02f091b049f19403a152f624f7b8a00c7724c6604`, block 483389834, selector `0x363e464b`): pushes UserOps through EntryPoint that make every victim Sodium account `approve()` the attacker contract for max allowance.
- **tx2** (`0x1cdba4c3f9c925e6d03ce8d07965a7521ee4e7258f6c5eeae8a7998886c2b9f0`, block 483390113, selector `0x96e676e5`): for each victim reads `balanceOf`, then `transferFrom(victim, attackerContract, balance)` for all five tokens, and finally forwards LUA + LUAUSD + ~1.6 ETH to the attacker EOA.

## Root cause — ERC-4337 signature bypass

Sodium is an ERC-4337 v0.6 smart account. Its `_validateSignature` calls
`checkValidSodiumSignature(hash, sig)`. For signature type `0x01` the account reads a 20-byte
`signer` **directly from the attacker-supplied signature blob** (`{0x01}{signer}{signatureBytes}`)
and passes it to OpenZeppelin:

```solidity
SignatureChecker.isValidSignatureNow(signer, hash, signatureBytes)
```

Because `signer` is attacker-controlled and is not the real owner:

1. `ECDSA.tryRecover(hash, signatureBytes)` returns `(address(0)/wrong, RecoverError)` **without reverting**.
2. `SignatureChecker` therefore falls back to the ERC-1271 branch: `signer.staticcall(abi.encodeWithSelector(0x1626ba7e, hash, signatureBytes))`.
3. `signer` is set to the **attacker's own contract**, which returns the ERC-1271 magic value `0x1626ba7e` → `isValidSignatureNow` returns `true`.

For the `executeWithSodiumAuthRecover` / `executeWithSodiumAuthSession` methodId branches,
`_validateSignature` then returns `0` (SIG_VALIDATION success) whenever `sessionKey == signer`
— both attacker-set. The check that should have bound the operation to the account owner instead
trusts an address embedded in the unauthenticated signature blob, so the attacker validates
arbitrary UserOps against every Sodium account and makes each one approve + get drained.

## PoC approach

`test/LumiFinance_exp.sol` forks Arbitrum at block `483389833`, then from the attacker EOA
(`vm.startPrank(EOA, EOA)` to set both `msg.sender` and `tx.origin`) calls the already-deployed
on-chain attacker contract with the two **real** calldata blobs in order (tx1 then tx2). No
attack logic is reconstructed — the exact on-chain bytes are replayed against the exact
pre-attack fork state. The test asserts the attacker EOA's LUA and LUAUSD balances strictly
increase and that total measured gains are positive.

## Result

```
[PASS] testExploit()
  Attacker EOA gain TOK_c3aBC (LUA)   : 44444.415238902046459663
  Attacker EOA gain TOK_1DD6b (LUAUSD): 61512.087280490418178501
  Attacker EOA gain native ETH        : 1.601793718853233682
```

The remaining USDC / USDC.e / USD₮0 proceeds are drained into the attacker contract
(`0x5636…`) rather than the EOA, matching the real on-chain transaction. Measured EOA profit:
**44,444.42 LUA + 61,512.09 LUAUSD + 1.6018 ETH**.

## Files

- `test/LumiFinance_exp.sol` — the replay PoC
- `basetest.sol`, `tokenhelper.sol`, `interface.sol` — harness
- `foundry.toml`, `remappings.txt`, `lib/forge-std` (symlink) — build config
- `output.txt` — passing `forge test` output

## Fix

**Check the Sodium network auth proof in validateUserOp, not only at execution.** For the
`executeWithSodiumAuthSession` and `executeWithSodiumAuthRecover` branches, `_validateSignature`
used to return 0 (valid) as soon as the `sessionKey` in the callData equalled the `signer` named
in the signature. The UserOp submitter chooses both. The Sodium network auth proof that is meant
to authorize that key was checked only later, in the execution phase. The patch also checks that
proof inside validation, with the same expiry and recover-nonce rules as the execution path. The
two helpers are `internal view` copies of `validateAddSessionProof` / `validateRecoverProof`. No
storage layout change and no interface change.

```diff
             assembly {
                 sessionKey := mload(add(addressBytes, 20))
             }
-            return sessionKey == signer ? 0 : 1;
+            (Recover memory recover, bytes memory authProof) = abi.decode(userOp.callData[4:], (Recover, bytes));
+            return sessionKey == signer && _isRecoverProofValid(recover, authProof) ? 0 : 1;
         }
 
         if (methodId == this.executeWithSodiumAuthSession.selector) {
 ...
                 // Allow session access if safe
                 isSafe = validator.validateUserOp(userOp) < 2;
             }
-            return sessionKey == signer && isSafe ? 0 : 1;
+            (AddSession memory addSession, bytes memory authProof) = abi.decode(userOp.callData[4:], (AddSession, bytes));
+            return sessionKey == signer && isSafe && _isAddSessionProofValid(addSession, authProof) ? 0 : 1;
         }
```

```diff
+    // The checks of validateAddSessionProof / validateRecoverProof as a bool, for the 4337 validation phase.
+    function _isAddSessionProofValid(AddSession memory _addSession, bytes memory _authProof) internal view returns (bool) {
+        if (_addSession.sessionExpires <= block.timestamp) return false;
+        bytes32 messageHash = _hashTypedData(keccak256(abi.encode(_ADD_SESSION_TYPEHASH, _addSession)));
+        return _readSodiumNetworkAuth().verifyProof(messageHash, _authProof);
+    }
+
+    function _isRecoverProofValid(Recover memory _recover, bytes memory _authProof) internal view returns (bool) {
+        if (_recover.recoverNonce < _readRecoverNonce()) return false;
+        bytes32 messageHash = _hashTypedData(keccak256(abi.encode(_RECOVER_TYPEHASH, _recover)));
+        return _readSodiumNetworkAuth().verifyProof(messageHash, _authProof);
+    }
```

**Why it stops the exploit.** A trace of tx1 shows what each malicious UserOp does. It calls
`executeWithSodiumAuthSession` with `sessionKey` = the attack contract, an empty auth proof and
no transactions. Its signature is `0x01` + the attack contract + one byte, and its
`paymasterAndData` is the attack contract + `0x095ea7b3` + a token. The forged signature
gets the op through `_validateSignature`. Then `validateUserOp` itself calls
`_approvePaymasterToken`, which approves the "paymaster" (the attack contract) for
`type(uint256).max` of the token. Execution ran out of gas and did nothing, but the approvals
had already been made during validation. With the patch, validation also asks the network auth
contract to verify the empty proof, and `verifyProof` reverts. `validateUserOp` reverts before
`_approvePaymasterToken` runs, and EntryPoint aborts tx1 with
`FailedOp(0, "AA23 reverted (or OOG)")`. On the original code tx1 leaves 117 allowances to the
attack contract and tx2 moves 44,444.42 LUA and 61,512.09 LUAUSD to the attacker EOA. On the
patched code no allowance exists, tx2 has nothing to pull, and the victims keep every token.

**Provenance.** No official Lumi Finance / Sodium post-mortem, fix commit or patched
implementation was found (the DeFiHackLabs index has no entry for this incident), so the fix is
derived from the verified source and a trace of tx1. Signature-only authorization of a
self-named key is not the whole problem: the `0x01` path is how a session key signs, and a
`signer` taken from the blob is safe once something binds that key to the account. For these two
methods the network auth proof is that binding, and it was missing from validation. Two
corrections to the sections above: the victims' `approve()` calls are not executed from the
UserOps' callData but made by `_approvePaymasterToken` during validation, and the
`executeWithSodiumAuthSession` execution never runs. `validateAddSessionProof` still ignores the
`bool` that `verifyProof` returns (`validateRecoverProof` requires it). That is left unchanged
because validation now checks the result before execution runs.

**Verified with Foundry.** The patched sources
([patch/src/contracts/Sodium.sol](patch/src/contracts/Sodium.sol),
[patch/src/contracts/base/SecurityManager.sol](patch/src/contracts/base/SecurityManager.sol))
are compiled with the implementation's exact compiler settings (bytecode match, immutable
`_entryPoint` carried over) and etched over the Sodium implementation at the fork block
([patch/runtime/](patch/runtime/0xb5bc46df04dee31d219e7664122e29eed9506b8b.hex)). Every victim
proxy delegatecalls it. [test/LumiFinance_patch.sol](test/LumiFinance_patch.sol) replays the two
real attacker transactions against both versions:

```bash
_shared/run_poc.sh 2026-07-LumiFinance_exp --match-path test/LumiFinance_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsSodiumAccounts` (control, original code) | PASS: tx1 leaves 117 allowances to the attack contract; the victims lose 44,444.42 LUA and 61,512.09 LUAUSD, all of it credited to the attacker EOA |
| `test_patched_exploitBlocked` (same two txs, patched code) | PASS: tx1 reverts with `FailedOp(0, "AA23 reverted (or OOG)")`, 0 allowances; tx2 pulls nothing; the victims keep 44,444.42 LUA, 61,512.09 LUAUSD and every other token |
| `test_patched_authorizedSessionStillWorks` (functionality) | PASS: with the network auth's `verifyProof` mocked to accept one proof and reject another, a session op carrying the accepted proof validates (0), executes, registers the session key and runs its transaction; the same op with the rejected proof fails validation (1) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay
tx1 against the fixed implementation. "Go to the fix" jumps to the new proof check in
`_validateSignature`, where the first victim's UserOp now fails and tx1 reverts.
