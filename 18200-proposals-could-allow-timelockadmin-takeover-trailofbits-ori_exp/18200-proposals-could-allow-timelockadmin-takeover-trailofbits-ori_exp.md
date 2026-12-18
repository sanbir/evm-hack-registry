# Timelock.admin takeover through a regular proposal — governance privilege escalation

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/access-control/missing-owner-check
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.md -->
<!-- date: 2021-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Governance administration can be seized by a proposal author |
| **Vulnerable contract** | Governor proposal execution / Timelock |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` (local synthetic reduction) |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-01 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Unrestricted proposal target for `setPendingAdmin` |

## TL;DR

The audited Governor path lets an ordinary proposal call the Timelock's privileged `setPendingAdmin`. The reduction records an attacker-controlled pending administrator when that transaction is included and executed.

## Background

Origin Dollar used a Governor plus Timelock split. The guardian had a special pending-admin queue, but regular proposal execution did not exclude the same target. This is an AuditVault report, not a claim of a historical on-chain exploit.

## The vulnerable code

```solidity
// Synthetic reduction in test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.sol
pendingAdmin = msg.sender; // @> proposal target is not restricted
```

## Root cause

Proposal execution accepts a privileged administrative selector without checking that only the dedicated guardian/timelock path may invoke it.

## Preconditions

- A proposal can be created and queued.
- Governance executes the proposal without filtering the Timelock-admin target.

## Attack walkthrough

1. `Exploit.run()` represents a proposal containing `setPendingAdmin`.
2. The vulnerable operation assigns `pendingAdmin` to the proposal caller.
3. The `Proof` event at [output.txt:361](output.txt) records the takeover.

## Diagrams

```mermaid
flowchart TD
    A[Attacker proposal] --> B[Governor executes target]
    B --> C[Timelock pendingAdmin overwritten]
    C --> D[Attacker can accept admin]
```

## Remediation

Reject `setPendingAdmin` in ordinary proposals, or make Governor inherit the Timelock authorization and retain one canonical admin queue.

## Fix

**Restrict setPendingAdmin to the timelock admin.** `setPendingAdmin` now requires `msg.sender == admin`, the check Origin shipped for this finding. `pendingAdmin` and `proposalExecuted` keep their slots; `admin` is appended and set to the literal `0x000000000000000000000000000000000000a11c`. The constructor takes no arguments. `run()` still tries to name the proposal caller as pending admin, and it calls `setPendingAdmin` internally, so that caller stays `msg.sender`. This is the fix Origin shipped ([PR #457](https://github.com/OriginProtocol/origin-dollar/pull/457)).

```diff
     address public pendingAdmin;
     bool public proposalExecuted;
+    address public admin;
     event Proof(address indexed attacker, address indexed pendingAdmin);

+    constructor() {
+        admin = 0x000000000000000000000000000000000000a11c;
+    }
+
     function run() external {
         // @> A regular proposal can include the privileged setPendingAdmin call.
-        pendingAdmin = msg.sender;
+        setPendingAdmin(msg.sender);
         proposalExecuted = true;
         emit Proof(msg.sender, pendingAdmin);
         require(pendingAdmin == msg.sender && proposalExecuted, "admin takeover not reproduced");
     }
+
+    /// TOB-OUSD-009: setPendingAdmin is onlyAdmin (Origin Dollar PR 457).
+    function setPendingAdmin(address newPendingAdmin) public {
+        require(msg.sender == admin, "Caller is not the admin");
+        pendingAdmin = newPendingAdmin;
+    }
```

**Why it stops the exploit.** `run()` used to set `pendingAdmin` to the caller and then require that takeover. The write now sits behind `require(msg.sender == admin, "Caller is not the admin")`. The call is internal, so `msg.sender` is still whoever called `run()`. The proposal caller fails `onlyAdmin` because that caller is not the fixed admin. The call reverts with `Caller is not the admin` before `proposalExecuted` is set and before the takeover `require` runs. `pendingAdmin` stays `address(0)`.

**Provenance.** Trail of Bits recommended rejecting `setPendingAdmin` inside `propose()` (TOB-OUSD-009). Origin first added that signature check ([PR #385](https://github.com/OriginProtocol/origin-dollar/pull/385)), then replaced it in [PR #457](https://github.com/OriginProtocol/origin-dollar/pull/457) because the filter was bypassable: `setPendingAdmin` is `onlyAdmin`, and the old `msg.sender == address(this)` require was removed so the admin calls it directly. The [fix log](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf) records this as "Fixed. setPendingAdmin is now adminOnly" (PRs #385, #432, #457). This reduction has no separate Timelock. `admin` is the literal `0x000000000000000000000000000000000000a11c`. The playground deploys `Exploit` and calls `run()` as that same account, so storing `msg.sender` as `admin` would have made the attacker the admin. The internal call leaves that caller as `msg.sender`, and `onlyAdmin` rejects them. Letting Governor inherit Timelock was the longer redesign; the admin check is the change that stops this bug.

**Verified with Foundry.** The patched contract is [patch/src/test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.sol](patch/src/test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.sol). [test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_patch.sol](test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_patch.sol) runs the same `Exploit.run()` against it, from the test contract and from `0x1111111111111111111111111111111111111111`.

```bash
_shared/run_poc.sh 18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_exp -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS (gas: 322140): `run()` completes, so the inner require holds and `pendingAdmin` is the caller |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS (gas: 519552): the test contract and `0x1111111111111111111111111111111111111111` both revert with `Caller is not the admin`; `pendingAdmin` stays `address(0)` and `proposalExecuted` stays false |
| `test_patched_adminCanSetPendingAdmin` (functionality) | PASS (gas: 511205): `0x000000000000000000000000000000000000a11c` sets `pendingAdmin` to `0xA11CE`; `0xB0B` reverts with `Caller is not the admin` and the value stays `0xA11CE` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `msg.sender == admin` require, which reverts because the proposal caller is not the fixed admin.

## How to reproduce

```bash
cd evm-hack-registry/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.md)
- [Trail of Bits Origin Dollar review](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf)
- [Synthetic test](test/18200-proposals-could-allow-timelockadmin-takeover-trailofbits-ori.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf*
