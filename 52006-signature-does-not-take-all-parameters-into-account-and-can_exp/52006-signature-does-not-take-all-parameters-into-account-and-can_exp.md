# Common Pool — signature omits nonce/expiry and can be reused

> **Vulnerability classes:** vuln/signature/incomplete-scope · vuln/auth/replay · genome: signature-replay · direct-drain

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt). PoC:
> [test/52006-signature-does-not-take-all-parameters-into-account-and-can_exp.sol](test/52006-signature-does-not-take-all-parameters-into-account-and-can_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52006-signature-does-not-take-all-parameters-into-account-and-can.md -->
<!-- date: 2024-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/halborn` · `has/github` · `has/poc` · `severity/high` · `sector/vault` · genome: `signature-replay` · `direct-drain` · `access-roles` · `permit-fork-replay` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can replay a used `allocateFunds` signature with a fresh nonce and re-trigger deposits/withdrawals against the pool |
| **Protocol** | [Common Pool / RFX](https://www.halborn.com/audits/rfx-exchange/common-pool) |
| **Vulnerable code** | `checkAllReports` / payload hash — signs only multicall data, not `sig.nonce` or `sig.expiry` |
| **Bug class** | Incomplete signature domain / replay |
| **Finding** | Halborn — RFX Common Pool · #52006 |
| **Report** | [halborn.com/audits/rfx-exchange/common-pool](https://www.halborn.com/audits/rfx-exchange/common-pool) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/52006-signature-does-not-take-all-parameters-into-account-and-can.md) |
| **Status** | Audit finding — fixed by removing signature auth in favor of access control. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Signed digest is `keccak256(abi.encode(DEPOSIT_STRUCT, multicall/amount))` only.
2. `sig.nonce` and `sig.expiry` are checked but **not bound** into the digest.
3. Observer re-submits the same signature bytes with `nonce = orderNonce` → second allocate succeeds.
4. HARM: pool inventory (2×1000e8) drained with one signature.

---

## The vulnerable code

```solidity
bytes32 input = keccak256(abi.encode(keccak256(bytes(DEPOSIT_STRUCT)), amount)); // @> VULN
// FIX: also encode sig.nonce and sig.expiry into input before signing/verifying
checkReport(sig, input, orderNonce);
```

## Root cause

Anti-replay fields exist in the struct and are validated against live state, but because they are outside the signed message an attacker can freely rewrite them to match the current epoch.

## Preconditions

- An approved signer has produced at least one valid `allocateFunds` signature (visible on-chain).
- Pool still holds inventory for another deposit of the same payload size.

## Attack walkthrough

1. Legitimate allocate with nonce 0 moves 1000e8 BTC to the market; `orderNonce = 1`.
2. Attacker copies signature bytes, sets `nonce = 1`, resubmits.
3. Recovery still succeeds; second 1000e8 leaves the pool.
4. **HARM:** double allocation from a single authorization.

## Diagrams

```mermaid
sequenceDiagram
    participant Signer
    participant Pool as CommonPool
    participant Attacker
    participant Market

    Signer->>Pool: allocateFunds sig nonce=0
    Pool->>Market: transfer 1000e8
    Note over Pool: orderNonce = 1
    Attacker->>Pool: same sig bytes nonce=1
    Pool->>Market: transfer 1000e8 again
    Note over Pool: signature still verifies #59; nonce not in digest
```

## Impact

Unauthorized re-allocation of pool funds; anyone can force deposits/withdrawals matching previously signed payloads.

## Sources

- [AuditVault finding #52006](https://github.com/Auditware/AuditVault/blob/main/findings/52006-signature-does-not-take-all-parameters-into-account-and-can.md)
- [Halborn report — Common Pool](https://www.halborn.com/audits/rfx-exchange/common-pool)
- Remediation discussion: [relative-finance/common-pool#22](https://github.com/relative-finance/common-pool/pull/22/files#r1759597582)

## Fix

**Gate allocateFunds on the fund manager and drop signature authorization.**
`allocateFunds` now requires `msg.sender` to be the named `FUND_MANAGER`, and it no
longer recovers a signer from the deposit payload. This is the fix RFX shipped
([Halborn Common Pool](https://www.halborn.com/audits/rfx-exchange/common-pool)):
signature checks were removed and the function was gated with
`onlyRole(FUND_MANAGER_ROLE)`. Storage layout is unchanged (`FUND_MANAGER` is a
constant). The reduced `allocateFunds(uint256, Signature)` ABI is kept so the
Exploit still sends the same call; the `Signature` argument no longer authorizes it.

```diff
     string public constant DEPOSIT_STRUCT = "Deposit(bytes32 multicall)";
+    address public constant FUND_MANAGER = address(0xF00D); // FIX: named fund manager (RFX: FUND_MANAGER_ROLE), not whoever deploys
     MockToken public immutable token;
     address public immutable market;

     function allocateFunds(uint256 amount, Signature calldata sig) external {
-        // ONLY the deposit payload is hashed — NOT sig.expiry / sig.nonce.
-        bytes32 input = keccak256(abi.encode(keccak256(bytes(DEPOSIT_STRUCT)), amount)); // @> VULN: signed digest omits nonce and expiry — signature is reusable across nonces
-        // FIX: input = keccak256(abi.encode(keccak256(bytes(DEPOSIT_STRUCT)), amount, sig.nonce, sig.expiry));
+        // FIX: RFX dropped signature auth and gated allocateFunds with FUND_MANAGER_ROLE.
+        require(msg.sender == FUND_MANAGER, "Unauthorized");
+        // Signature stays in the ABI so the Exploit still sends the same call; it no longer authorizes.
 
-        checkReport(sig, input, orderNonce);
-
         orderNonce += 1;
         token.transfer(market, amount);
     }
```

**Why it stops the exploit.** The attack submits `allocateFunds` from the Exploit
contract, first with a fresh signature and then again with the same signature bytes
and a bumped nonce. After the fix the first call hits
`require(msg.sender == FUND_MANAGER)` and reverts with `Unauthorized`. The pool
keeps its 2000e8 BTC, the market receives nothing, and `orderNonce` stays 0. The
named fund manager can still allocate.

**Provenance.** Halborn recommended binding `orderNonce` and `expiry` into the
signed payload. RFX instead removed signature authorization and required
`FUND_MANAGER_ROLE`, which is the change this patch applies. The later verified
CommonPool on zkSync (`0xE43824A7Ab9B3920fFe5BbA40E517ccaDdFd97C6`) exposes
`allocateFunds` with that role check and without a `Signature` argument. The
`relative-finance/common-pool` repository and PR 22 now return 404. One model
adjustment: the Exploit deploys the pool, so granting the role to the constructor's
`msg.sender` would make the attacker the fund manager. The constructor still takes
only `(token, market)`, so the patched pool names `FUND_MANAGER` as constant
`0xF00D`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52006-signature-does-not-take-all-parameters-into-account-and-can.sol](patch/src/test/52006-signature-does-not-take-all-parameters-into-account-and-can.sol);
[test/52006-signature-does-not-take-all-parameters-into-account-and-can_patch.sol](test/52006-signature-does-not-take-all-parameters-into-account-and-can_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: one signature allocates twice; market holds 2000e8, pool is empty, `orderNonce` is 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Unauthorized`; pool keeps 2000e8, market holds 0, `orderNonce` is 0 |
| `test_patched_fundManagerAllocateStillWorks` (functionality) | PASS: an observer is rejected; the fund manager allocates 1000e8 twice and the pool is emptied |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to
replay the same attack against the fixed pool. "Go to the fix" stops on the
`FUND_MANAGER` check that now reverts.
