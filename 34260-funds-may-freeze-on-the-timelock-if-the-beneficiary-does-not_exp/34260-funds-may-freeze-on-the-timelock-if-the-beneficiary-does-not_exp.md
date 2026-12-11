# dForce — 100 tokens freeze when the beneficiary cannot call claim

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/access-control/broken-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not.md -->
<!-- date: 2023-09 -->

## Key info

| | |
|---|---|
| **Protocol** | dForce DefaultTimeLock |
| **Finding** | MixBytes dForce Lending v2, AuditVault 34260 |
| **Vulnerable code** | `DefaultTimeLock.claim` |
| **Harm** | 100 tokens locked for an immutable contract stay in the timelock |
| **Chain** | local synthetic |

## TL;DR

`claim` requires `msg.sender == beneficiary`. The beneficiary here is a contract with no functions. It cannot call `claim`. A depositor or anyone else who calls `claim` reverts. The timelock still holds the 100 tokens and the sink's balance is 0. `claimFixed` drops the caller check and the same agreement delivers the 100 tokens to the sink. That is the recommended fix: any account may invoke `claim`.

## The vulnerable code

```solidity
function claim(uint256 id) external {
    Agreement storage a = agreements[id];
    require(a.open, "closed");
    // @> VULN: a beneficiary contract with no way to call claim can never receive the tokens
    require(msg.sender == a.beneficiary, "beneficiary");
    a.open = false;
    token.transfer(a.beneficiary, a.amount);
}
```

The audited line is the beneficiary check in `DefaultTimeLock` agreement execution. The source repo is no longer public. The check is the one the report describes.

## Root cause

Claim is both the release path and an authentication check that the beneficiary itself must satisfy. A beneficiary that is immutable and has no call path can never satisfy it. The tokens have already left the depositor.

## Preconditions

An agreement is created for 100 tokens with the sink as beneficiary. The sink's runtime has no functions. The depositor approved the timelock.

## Attack walkthrough

1. `execute(sink, 100)` transfers 100 tokens into the timelock.
2. The exploit calls `claim`. It is not the beneficiary.
3. The require reverts.
4. The timelock balance is 100. The sink balance is 0.

The control calls `claimFixed` on a fresh agreement. The sink receives 100 and the timelock balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Depositor locks 100 tokens for a contract"] --> B["Agreement beneficiary is the sink"]
    B --> C["Sink has no claim function"]
    C --> D["Another caller hits the beneficiary check"]
    D --> E["claim reverts"]
    E --> F["100 tokens remain in the timelock"]
```

## Impact

The sink is owed 100 tokens and cannot receive them. They sit in `DefaultTimeLock` until the owner intervenes with a different release path. Any beneficiary that cannot send a transaction is in the same position.

## Remediation

Allow any account to call `claim`, and still send the tokens to the stored beneficiary.

## Fix

**Let any account call claim; the tokens still go to the stored beneficiary.** `claim` loses its
`require(msg.sender == a.beneficiary)` check. The open check, the `a.open = false` write and the
transfer to `a.beneficiary` are unchanged, as are the storage layout and the interface. The two
changed lines are replaced in place, so no other line moves.

```diff
     function claim(uint256 id) external {
         Agreement storage a = agreements[id];
         require(a.open, "closed");
-        // @> VULN: a beneficiary contract with no way to call claim can never receive the tokens
-        require(msg.sender == a.beneficiary, "beneficiary");
+        // FIX: any account may call claim. The tokens still go to the stored beneficiary,
+        // so a beneficiary contract that cannot call claim itself still receives them.
         a.open = false;
         token.transfer(a.beneficiary, a.amount);
     }
```

**Why it stops the exploit.** The harm is that nobody can release an agreement whose beneficiary
cannot send a transaction. With the fix, the exploit's call to `claim` (it is not the beneficiary)
succeeds and transfers the 100 tokens to the sink. The caller cannot redirect them: the recipient
is still the stored `a.beneficiary`. In the PoC run `claimReverted` is false and `frozen` is 0, so
the run's `require(claimReverted, "claimed")` reverts and the run is rolled back. Replaying the
same two calls without the PoC's assertions leaves the sink with 100 tokens and the timelock with 0.

**Provenance.** MixBytes' recommendation: allow any account to invoke `claim`
([report, finding 3](https://github.com/mixbytes/audits_public/blob/master/dForce/Lending%20v2/README.md#3-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not-implement-claim)).
The report marks the finding fixed in dforce-network/LendingContracts commit `8ad82e8`, but that
repository is not public (GitHub returns 404), so the shipped code could not be compared. The
patch applies the recommendation to this PoC's `DefaultTimeLock`. The file's `claimFixed`
control function is left as it is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not.sol](patch/src/test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not.sol);
[test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not_patch.sol](test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attack` (control, original code) | PASS: third-party `claim` reverts; the timelock holds 100 tokens, the sink 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `claimed`; the depositor keeps its 100, the timelock holds 0; the same `execute` + third-party `claim` pays the sink 100 tokens |
| `test_patched_claimPaysStoredBeneficiaryOnce` (functionality) | PASS: a stranger's `claim` pays the sink 100 and the stranger 0; a second `claim` reverts with `closed`; an EOA beneficiary still claims its own 200 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed timelock. "Go to the fix" stops on the transfer to the beneficiary
that now runs for a caller who is not the beneficiary.

## How to reproduce

```bash
cd 34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not_exp
forge test -vv
```

## Sources

- AuditVault finding 34260
- https://github.com/mixbytes/audits_public/blob/master/dForce/Lending%20v2/README.md
- `DefaultTimeLock.sol` at dforce-network/LendingContracts `6f3a7b69`, fixed in commit `8ad82e8ef3dc4568d6bd4d8f06e13cec651d28d0`
