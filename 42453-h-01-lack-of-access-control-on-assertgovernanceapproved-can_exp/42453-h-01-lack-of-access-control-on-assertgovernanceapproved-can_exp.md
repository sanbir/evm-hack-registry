# Behodler / LimboDAO — `assertGovernanceApproved` has no access control (anyone can lock a user's funds)

> **Vulnerability classes:** vuln/access-control/missing-check · vuln/dos/frozen-funds · impact/loss-of-funds/locked-funds · impact/mev/frontrun
>
> **Reproduction:** the test deploys the ACTUAL audited `FlashGovernanceArbiter` (vendored from the Code4rena 2022-01-behodler repo) and shows an unauthorized third party force-pulling and time-locking an approving user's EYE deposit.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can.md -->
<!-- date: 2022-01 -->

## Root cause

`FlashGovernanceArbiter.assertGovernanceApproved` is declared `public` with **no access control** and trusts its `sender` argument as the `transferFrom` source:

```solidity
function assertGovernanceApproved(address sender, address target, bool emergency) public {
    if (
        IERC20(flashGovernanceConfig.asset).transferFrom(sender, address(this), flashGovernanceConfig.amount) &&
        pendingFlashDecision[target][sender].unlockTime < block.timestamp
    ) {
        require(emergency || (block.timestamp - security.lastFlashGovernanceAct > security.epochSize), "...");
        pendingFlashDecision[target][sender] = flashGovernanceConfig;
        pendingFlashDecision[target][sender].unlockTime += block.timestamp; // locked into the future
        ...
    } else {
        revert("LIMBO: governance decision rejected.");
    }
}
```

The function never checks that `msg.sender == sender`. Any address can pass a **victim** as `sender`. As soon as that victim has approved the arbiter for `flashGovernanceConfig.amount` of `flashGovernanceConfig.asset` (EYE) — the legitimate precondition for making a flash-governance decision — an attacker who front-runs (or simply observes) that approval can invoke `assertGovernanceApproved(victim, anyTarget, true)`. The victim's deposit is pulled into the arbiter and its `unlockTime` is pushed `flashGovernanceConfig.unlockTime` into the future, so the victim cannot `withdrawGovernanceAsset` until the lock expires. As the C4 judge noted, *"a `transferFrom()` with `from` not being hard-coded as `msg.sender` is evil."*

The audited contract is vendored verbatim at [`src/behodler/contracts/DAO/FlashGovernanceArbiter.sol`](src/behodler/contracts/DAO/FlashGovernanceArbiter.sol) (with its real `Governable` base and facades under `src/behodler/contracts/DAO/` and `src/behodler/contracts/facades/`).

## Reproduction

The test deploys the real `FlashGovernanceArbiter` (its `LimboDAO` dependency — used only in the constructor for `getFlashGoverner()`, never in the exploit path — is a stub; EYE is a minimal ERC20, the opaque deposit token the arbiter treats via `IERC20`). Flash governance is configured during the protocol's `configured == false` setup phase (deposit = 100 EYE, unlock = 1 day). Alice approves the arbiter and Bob then locks her funds:

```bash
cd 42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_exp
../_shared/run-poc/run_poc.sh 42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_exp -vvvvv
```

Expected result: `1 passed`. The assertions in [`test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_exp.sol`](test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_exp.sol) prove the concrete harm with numbers:

- `asset.balanceOf(alice)` goes from `100e18` → **0** (Alice's EYE force-pulled).
- `asset.balanceOf(arbiter)` becomes **100e18** (deposit captured by the arbiter).
- `pendingFlashDecision[target][alice].unlockTime` = `86401` > `block.timestamp` — the deposit is time-locked.
- Alice's own `withdrawGovernanceAsset` **reverts** with `"Limbo: Flashgovernance decision pending."` — she cannot recover her funds until the lock expires.

Bob spent no EYE and had no allowance of his own; the entire loss falls on Alice, and any user with an outstanding approval can be hit at once.

## Attack sequence

```mermaid
sequenceDiagram
    participant Alice as Alice (victim)
    participant EYE as EYE token
    participant Bob as Bob (attacker)
    participant FGA as FlashGovernanceArbiter

    Note over FGA: configured == false, config = EYE / 100e18 / 1 day
    Alice->>EYE: approve(FGA, 100e18)
    Note over Bob: observes / front-runs the approval
    Bob->>FGA: assertGovernanceApproved(Alice, target, emergency=true)
    FGA->>EYE: transferFrom(Alice, FGA, 100e18)
    EYE-->>FGA: true (Alice -> 0, FGA -> 100e18)
    FGA->>FGA: pendingFlashDecision.unlockTime = now + 1 day
    Alice->>FGA: withdrawGovernanceAsset(target, EYE)
    FGA-->>Alice: revert "Flashgovernance decision pending"
```

## Sources

- [AuditVault finding #42453](https://github.com/Auditware/AuditVault/blob/main/findings/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can.md)
- [Code4rena report — 2022-01 Behodler](https://code4rena.com/reports/2022-01-behodler)
- [Vulnerable source `contracts/DAO/FlashGovernanceArbiter.sol` @ `ce1e789`](https://github.com/code-423n4/2022-01-behodler/blob/main/contracts/DAO/FlashGovernanceArbiter.sol#L60-L81)

## Fix

**Allow only LimboDAO or a governed contract to call `assertGovernanceApproved`.** The function now carries the `flashEnabled` modifier: `msg.sender` must be the DAO or an address listed in `governed`. `setGoverned` is gated by `onlySuccessfulProposal`. Existing storage fields keep their order; `governed` is appended after them. The `assertGovernanceApproved(address,address,bool)` interface is unchanged, so a Governable contract can still pass the user as `sender`. This is the access control Behodler shipped ([limbo commit b215ce9](https://github.com/Behodler/limbo/commit/b215ce9dec9fa6a9b0a8cdc39ac84d3a9ab7acb1)).

```diff
         address sender,
         address target,
         bool emergency
-    ) public {
+    ) public flashEnabled {
         if (
             IERC20(flashGovernanceConfig.asset).transferFrom(sender, address(this), flashGovernanceConfig.amount) &&
             pendingFlashDecision[target][sender].unlockTime < block.timestamp
```

```diff
     function setEnforcement(bool enforce) public {
         enforceLimitsActive[msg.sender] = enforce;
     }
+
+    // FIX: only LimboDAO or a contract it has enabled may pull a flash-governance deposit.
+    mapping(address => bool) public governed;
+
+    function setGoverned(address[] calldata governables, bool[] calldata isGoverned) external onlySuccessfulProposal {
+        require(governables.length == isGoverned.length, "LIMBO: length mismatch");
+        for (uint256 i = 0; i < governables.length; i++) {
+            governed[governables[i]] = isGoverned[i];
+        }
+    }
+
+    modifier flashEnabled() {
+        require(msg.sender == DAO || governed[msg.sender], "LIMBO: EP");
+        _;
+    }
 }
```

**Why it stops the exploit.** The Exploit calls `assertGovernanceApproved(victim, target, true)` while the victim still holds 100 EYE and has approved the arbiter. The Exploit is neither the DAO nor listed in `governed`, so `flashEnabled` reverts with `LIMBO: EP` before `transferFrom`. `run()` reverts, the victim keeps 100 EYE, the arbiter holds 0, and no `pendingFlashDecision` is written. A contract that governance has enabled can still pull an approving user's 100 EYE, and that user can withdraw after the one-day lock.

**Provenance.** Code4rena recommended allowing only certain addresses to call the function; the duplicate finding asked that only a Governable contract invoke it. Behodler shipped that as limbo PR #16 (commit `b215ce9`): `governed`, `setGoverned`, and `flashEnabled` with revert `LIMBO: EP`. The patch applies only that access-control change. Later limbo rewrites of the deposit math are left out. Requiring `sender == msg.sender` would break Governable, which calls `assertGovernanceApproved(msg.sender, address(this), emergency)`.

**Verified with Foundry.** The patched copy is [patch/src/test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can.sol](patch/src/test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can.sol). [test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_patch.sol](test/42453-h-01-lack-of-access-control-on-assertgovernanceapproved-can_patch.sol) runs the same `Exploit` against it. The control is the original test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_anyone_can_lock_an_approving_users_collateral` (control, original code) | PASS: Alice's 100 EYE is pulled into the arbiter and `withdrawGovernanceAsset` reverts while the lock is open |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `LIMBO: EP`; the victim keeps 100 EYE and the arbiter holds 0 |
| `test_patched_governedCallerLocksAndUserWithdraws` (functionality) | PASS: a governed caller pulls 100 EYE for an approving user; after the lock the user withdraws the 100 EYE; an unlisted caller still reverts with `LIMBO: EP` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed arbiter. "Go to the fix" stops on the `flashEnabled` check that now reverts.
