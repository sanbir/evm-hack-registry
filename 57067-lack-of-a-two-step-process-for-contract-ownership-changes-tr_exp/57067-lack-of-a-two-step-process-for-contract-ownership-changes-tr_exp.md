# Reserve — one-step ownership transfer lets the new address sweep 1000

> **Vulnerability classes:** vuln/access-control/missing-check · vuln/dependency/upgradeable-contract

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr.md -->
<!-- date: 2022-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Reserve |
| **Finding** | Trail of Bits, AuditVault 57067 |
| **Vulnerable code** | `Vault.commitOwner` / `_transferOwnership` |
| **Harm** | The attacker becomes owner in one step and sweeps 1000. Two-step accept fails and pays 0. |
| **Chain** | local synthetic |

## TL;DR

`OwnableUpgradeable._transferOwnership` writes `_owner = newOwner` in the same call. There is no pending owner and no accept. Once the vault's owner names the attacker, that address is owner before anyone can correct the transaction. The previous owner's follow-up `transferOwnership` reverts, and the attacker calls `sweep` and receives the vault's 1000 tokens. A two-step transfer only stores `pendingOwner`. The real owner then points that slot at a guardian. The attacker's `acceptOwnership` reverts, `sweep` reverts, and the 1000 stays in the vault.

## The vulnerable code

```solidity
function _transferOwnership(address newOwner) internal virtual {
    address oldOwner = _owner;
    _owner = newOwner;
    emit OwnershipTransferred(oldOwner, newOwner);
}
```

The reduction keeps that assignment and nothing else:

```solidity
require(msg.sender == address(this), "vault");
// @> VULN: one step. The new address is owner immediately, so the transfer cannot be reversed.
owner = newOwner;
```

```diff
- owner = newOwner;
+ pendingOwner = newOwner;
+ // new owner must call acceptOwnership, and the current owner can replace pendingOwner until then
```

## Root cause

The owner slot and the right to move funds change in one call. A wrong address, or a transaction whose recipient is the attacker, cannot be unwound by the previous owner, because `onlyOwner` now fails for them. Two-step leaves the current owner in place until the pending address calls `acceptOwnership`, and the current owner can replace `pendingOwner` before that call.

## Preconditions

The vault holds 1000 tokens. The current owner is a hot contract that calls `transferOwnership`. The landed call names the attacker. No second block is required: the correction attempt is the next call in the same transaction, and it already fails.

## Attack walkthrough

1. The hot owner calls `transferOwnership(attacker)`.
2. `commitOwner` sets `owner` to the attacker.
3. The hot owner calls `transferOwnership(guardian)` to undo it. `onlyOwner` reverts. The call returns false.
4. The attacker calls `sweep`. `onlyOwner` passes.
5. The vault transfers its 1000 token balance to `owner`, which is the attacker.

The control `transferOwnership` writes `pendingOwner` and does not touch `owner`. The hot owner first nominates the attacker, then replaces the pending address with the guardian. The attacker calls `acceptOwnership` and it reverts, because `msg.sender` is not the pending owner. `sweep` reverts. The attacker balance is 0 and the vault still holds 1000.

## Diagrams

```mermaid
flowchart TD
    A["Hot owner calls transferOwnership with the attacker"] --> B["owner is set in the same call"]
    B --> C["The correction call reverts"]
    C --> D["Attacker sweep transfers 1000"]
    D --> E["Two-step only writes pendingOwner"]
    E --> F["Owner replaces pending with the guardian"]
    F --> G["Attacker acceptOwnership reverts and the 1000 stays"]
```

## Impact

The attacker is the vault owner and receives its 1000 tokens. The previous owner cannot reverse the transfer. On the two-step vault the same attacker cannot complete acceptance after the pending address is corrected, and receives 0.

## Remediation

Use a two-step transfer. `transferOwnership` stores a pending owner. `acceptOwnership` requires `msg.sender` to be that address and only then writes `owner`. Until accept, the current owner can point the pending slot elsewhere.

## Fix

**Make ownership transfer two-step: nominate, then the nominee accepts.** `transferOwnership`
now only stores `pendingOwner`, and the nominee becomes owner by calling `acceptOwnership()`,
which also clears the pending slot. The self-call helper `commitOwner`, which existed only to
write `owner` in one step, is replaced by `acceptOwnership` in the same lines. The storage
layout and every other function are unchanged.

```diff
     function transferOwnership(address newOwner) external virtual onlyOwner {
-        this.commitOwner(newOwner);
+        pendingOwner = newOwner; // FIX: step 1 only nominates. owner is unchanged until the nominee accepts.
     }
 
-    function commitOwner(address newOwner) external {
-        require(msg.sender == address(this), "vault");
-        // @> VULN: one step. The new address is owner immediately, so the transfer cannot be reversed.
-        owner = newOwner;
+    function acceptOwnership() external {
+        require(msg.sender == pendingOwner, "not pending"); // FIX: step 2, only the nominee can take ownership
+        delete pendingOwner;
+        owner = msg.sender;
     }
```

**Why it stops the exploit.** The attack needs the mistaken `transferOwnership(attacker)` to
make the attacker owner at once. With the fix that call only sets `pendingOwner`; the hot owner
keeps `onlyOwner`, so its correction to the guardian now succeeds and replaces the nomination.
The attacker's `sweep` then fails `onlyOwner` with `owner`, the whole run reverts, and the vault
keeps its 1000 tokens. An `acceptOwnership` call from the attacker would revert with
`not pending`.

**Provenance.** This is Trail of Bits' short-term recommendation for TOB-RES-2 in the
[August 2022 review](https://github.com/trailofbits/publications/blob/master/reviews/2022-08-reserve-protocol-securityreview.pdf):
the owner proposes an address and the transfer completes when that address accepts. The public
report has no fix log for this finding. Reserve's later `MainP1` no longer inherits
`OwnableUpgradeable`; it uses its AccessControl-based `Auth` mixin with an `OWNER` role, which
is a different model from a pending owner. The patch applies the recommendation to the PoC's
own `Vault`, and clears `pendingOwner` on accept as OpenZeppelin's `Ownable2Step` does.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr.sol](patch/src/test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr.sol);
[test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr_patch.sol](test/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_becomes_owner_and_pulls_1000` (control, original code) | PASS: the attacker is owner and holds 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `owner`; owner is still the hot owner, the vault keeps 1000, the attacker holds 0 |
| `test_patched_ownerCanCorrectNomination` (the attack's steps) | PASS: the correction succeeds, `acceptOwnership` reverts with `not pending`, `sweep` reverts with `owner` |
| `test_patched_twoStepHandOffWorks` (functionality) | PASS: the guardian accepts, becomes owner, the old owner loses its rights, and the guardian sweeps 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the line that now only nominates
the attacker.

## How to reproduce

```bash
cd 57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57067-lack-of-a-two-step-process-for-contract-ownership-changes-tr.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/2022-08-reserve-protocol-securityreview.pdf
- Reduced from `OwnableUpgradeable._transferOwnership` as quoted in that review (`_owner = newOwner` in one step). Reserve `Main` inherits it.
