# Kinto: resetting to one signer leaves policy 2 and sticks 1000

> **Vulnerability classes:** vuln/auth/signature-validation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.md -->
<!-- date: 2024-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Kinto |
| **Finding** | MixBytes Kinto, AuditVault 30497 |
| **Vulnerable code** | `KintoWallet._resetSigners` |
| **Harm** | Policy stays 2 with one owner. The execute of 1000 reverts. The control sets policy to 1 and pays 1000 |
| **Chain** | local synthetic |

## TL;DR

This is not the `deployContract` front-run. `_resetSigners` replaces `owners` and does not touch `signerPolicy`. A wallet on policy 2 (n-1 of two signers) is reset to one owner. Policy stays 2. `_validateSignature` skips the single-signer branch, sees `owners.length != 2`, and calls the three-signature extract, which reverts on a 65-byte signature. 1000 minted to the wallet stays there. The control writes `signerPolicy = 1` when the new array has one owner. The same signature then pays 1000.

## The vulnerable code

```solidity
function _resetSigners(address[] calldata newSigners) internal {
    require(newSigners.length > 0 && newSigners.length <= 3, "len");
    require(newSigners[0] == owner0, "first");
    // @> VULN: signerPolicy is left unchanged when the owner set shrinks
    owners = newSigners;
}
```

With one owner and policy 2 the validator does not take `signerPolicy == 1`. It takes the `else` of `owners.length == 2` and requires a 195-byte signature. The owner's 65-byte signature reverts. `execute` never transfers.

## Root cause

Signer count and signer policy are updated by different functions. `resetSigners` changes the count only. Policy 2 with one owner is a state `setSignerPolicy` itself would reject (`policy == 1 || owners.length > 1`), but the reset bypasses that check.

## Preconditions

The wallet has two owners and `signerPolicy == 2`, then `resetSigners` is called with one address. The wallet holds 1000. No timestamp change. The 7-day recovery path is not required to show the stuck balance: normal execution already reverts.

## Attack walkthrough

1. Arm two owners and set policy to 2. See [output.txt](output.txt).
2. `resetSigners` stores one owner. Policy is still 2.
3. Mint 1000 to the wallet.
4. `execute` with the remaining owner's 65-byte signature reverts inside the three-signature check.
5. The wallet balance is 1000.
6. The control uses `resetSignersFixed`, which sets policy to 1. The same signature pays the owner 1000 and the wallet balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Two owners and policy 2"] --> B["resetSigners to one owner"]
    B --> C["owners.length is 1"]
    C --> D["signerPolicy stays 2"]
    D --> E["Validation asks for three signatures"]
    E --> F["65-byte signature reverts"]
    F --> G["1000 stays in the wallet"]
```

## Impact

The owner cannot execute. 1000 is stuck until some other path changes the policy. The fixed reset pays the 1000 in the same transaction shape.

## Remediation

When `newSigners.length == 1`, set `signerPolicy` to the single-signer policy inside `_resetSigners`.

## Fix

**Reject a signer reset that leaves a multi-signer policy with one owner.** `_resetSigners` gains
one check, `signerPolicy == SINGLE_SIGNER || newSigners.length > 1`: the rule `setSignerPolicy`
already enforces (`policy == 1 || owners.length > 1`), now applied to the new owner set. It
replaces the VULN comment line, so no other line moves. The storage layout, the interface,
`setSignerPolicy`, the validator and the control's `resetSignersFixed` are unchanged.

```diff
         require(newSigners.length > 0 && newSigners.length <= 3, "len");
         require(newSigners[0] == owner0, "first");
         owners = newSigners;
-        // @> VULN: signerPolicy is left unchanged when the owner set shrinks
+        require(signerPolicy == SINGLE_SIGNER || newSigners.length > 1, "owners"); // FIX: same rule as setSignerPolicy
         stepOwners = owners.length;
     }
```

**Why it stops the exploit.** The harm needs the wallet to reach policy 2 with one owner. That
state sends every signature to the three-signature branch, which reverts. With the fix, the
reset to `[owner0]` under policy 2 reverts with `owners`. The revert unwinds `shrinkToOne` and
the whole run, so 1000 is never minted into a bricked wallet. Run step by step, the failed reset
leaves the wallet with two owners and policy 2. The 1000 minted afterwards is executed out to
the owner with one valid signature out of two, and the wallet balance goes back to 0.

**Provenance.** MixBytes marks the finding fixed in kinto-core
[11d2848](https://github.com/KintoXYZ/kinto-core/commit/11d2848864325ab3cacb0e770b95e19963dfbf23).
In the wallet at that commit, `resetSigners(newSigners, policy)` takes the policy as an argument
and `_resetSigners` calls `setSignerPolicy(policy)` after replacing `owners`. The
`policy == 1 || owners.length > 1` check therefore runs against the new owners. The call is
skipped when the passed policy equals the current one, so `resetSigners([owner], 2)` on a policy-2
wallet could still brick it. Current
[kinto-core](https://github.com/KintoXYZ/kinto-core/blob/main/src/wallet/KintoWallet.sol) closes
that with `_checkSignerPolicy(newPolicy, newSigners.length)`, which reverts for the n-1 and
two-signer policies with a single signer. The patch keeps this PoC's one-argument
`resetSigners` and applies that same check with the wallet's current policy. MixBytes
recommended checking the policy and adjusting it, and the Remediation above suggests switching
to the single-signer policy. Neither shipped version changes the policy silently: both reject the
combination, and the patch follows them.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.sol](patch/src/test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.sol);
[test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown_patch.sol](test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_policy_stays_2_and_1000_is_stuck` (control, original code) | PASS: policy 2, owners 1, execute fails, 1000e18 stuck |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `owners`; wallet back at policy 1, one owner, balance 0; step by step the reset reverts, two owners and policy 2 stay, and the 1000e18 minted afterwards is paid to the owner |
| `test_patched_singleSignerResetAndExecute` (functionality) | PASS: a policy-1 wallet resets to one owner and a 65-byte signature pays 1000e18 |
| `test_patched_policyTwoStillWorks` (functionality) | PASS: under policy 2 a signature set with no valid owner reverts with `sig`, one valid signature out of two pays 1000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed wallet. "Go to the fix" stops on the new check in `_resetSigners`,
where the reset to one owner reverts.

## How to reproduce

```bash
cd 30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Kinto/README.md#4-dos-kintowallet-contract
- Wallet: https://github.com/KintoXYZ/kinto-core/blob/f7dd98f66b9dfba1f73758703b808051196e740b/src/wallet/KintoWallet.sol
- Repo: KintoXYZ/kinto-core@f7dd98f66b9dfba1f73758703b808051196e740b
- Synthetic: [test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.sol](test/30497-dos-kintowallet-contract-mixbytes-none-kinto-markdown.sol)
