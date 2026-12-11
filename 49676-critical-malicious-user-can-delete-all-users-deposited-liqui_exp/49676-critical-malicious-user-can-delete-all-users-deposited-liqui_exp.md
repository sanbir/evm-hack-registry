# QuantAMM: missing onlyVault lets a caller pop every depositor's FeeData

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49676-critical-malicious-user-can-delete-all-users-deposited-liqui.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50,000 BPT stuck in the hook after five deposits are deleted |
| **Vulnerable contract** | `Hook.onAfterRemoveLiquidity` |
| **Attacker EOA** | `0x4967600000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `onAfterRemoveLiquidity` trusts `userData` and has no `onlyVault` |

## TL;DR

Bob deposits 10,000 BPT five times. `onAfterRemoveLiquidity` is supposed to be called by the vault. Without `onlyVault`, the attacker passes Bob's address in `userData` and the hook pops all five `FeeData` rows. Bob's `removeLiquidityProportional` then reverts `WithdrawalByNonOwner`, and the 50,000 BPT stays in the hook. The fixed hook rejects the outsider call, the rows remain, and Bob withdraws.

## Background

CodeHawks QuantAMM, 20 December 2024 to 15 January 2025, reported by perseverance. The hook's `onAfterRemoveLiquidity` deletes per-user fee rows that record BPT amount and token id. The recommended fix is the `onlyVault` modifier.

## The vulnerable code

```solidity
modifier onlyVault() {
    if (onlyFromVault) require(msg.sender == vault, "vault");
    _;
}
address user;
assembly {
    user := shr(96, mload(add(userData, 32)))
}
// @> VULN: onlyVault is absent, so this pop deletes FeeData for the user encoded by the caller
rows.pop();
```

The vulnerable deployment sets `onlyFromVault` to false, so the modifier does not check the caller.

## Root cause

The user whose rows are deleted comes from caller-supplied `userData`, and the function is not restricted to the vault.

## Preconditions

- Bob has five `FeeData` rows of 10,000 BPT each. The tokens sit on the hook.
- The caller can pass `abi.encodePacked(bob)` and `bptAmountIn` equal to the sum.

## Attack walkthrough

1. Bob deposits 10,000 BPT five times. The hook holds 50,000.
2. The attacker calls `onAfterRemoveLiquidity` with Bob packed into `userData`.
3. The loop pops every row. `feeLength(bob)` is 0.
4. Bob's removal sums the rows, finds 0, and reverts `WithdrawalByNonOwner`.
5. The hook still holds 50,000 BPT.
6. With `onlyVault` on, the same call reverts, the five rows stay, and Bob withdraws all 50,000.

## Diagrams

```mermaid
flowchart TD
    A["Bob deposits 10,000 BPT five times"] --> B["Attacker calls onAfterRemoveLiquidity"]
    B --> C["userData is decoded as Bob"]
    C --> D["VULN pops every FeeData row"]
    D --> E["removeLiquidity reverts WithdrawalByNonOwner"]
    E --> F["50,000 BPT stays in the hook"]
```

## Fix

**Let only the vault call onAfterRemoveLiquidity.** The hook's `onlyVault` modifier now always
requires `msg.sender == vault` instead of checking it only when the `onlyFromVault` flag is set.
That is what the audit's recommended `onlyVault` on `onAfterRemoveLiquidity` does. The flag, the
constructor, the storage layout and the interface are unchanged; the only other edit is the
comment above the pop.

```diff
     modifier onlyVault() {
-        if (onlyFromVault) require(msg.sender == vault, "vault");
+        require(msg.sender == vault, "vault"); // FIX: always enforced, not only when onlyFromVault is set
         _;
     }
```

**Why it stops the exploit.** The attack needs an outside caller to reach the loop that pops
`FeeData` rows for the user packed into `userData`. With the fix the attacker's
`onAfterRemoveLiquidity` call reverts with `vault` before `userData` is read, so Bob keeps all
five rows. `Exploit.run()` then reverts with `wipe` and the whole transaction rolls back: no row
is deleted and no BPT is left stuck in the hook (Playground "profit" 0, against 50,000 BPT on the
original code). Called on its own after Bob's five deposits, the outsider call reverts and Bob
withdraws his full 50,000 BPT.

**Provenance.** The CodeHawks QuantAMM finding (perseverance) recommends adding Balancer's
`onlyVault` modifier to `UpliftOnlyExample.onAfterRemoveLiquidity`. No shipped fix was found: on
QuantAMM-V1's `main`, `uplift-only-corrections` and `Uplift-corrections-update-weight-runner-version`
branches the function still carries only `onlySelfRouter(router)`, and `router` is a parameter the
caller chooses. This PoC models the hook with `onlyVault` already present but switched off by the
`onlyFromVault` deployment flag (the `Exploit` deploys it with `false`), so the patch makes the
check unconditional, as Balancer's `onlyVault` is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui.sol](patch/src/test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui.sol);
[test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui_patch.sol](test/49676-critical-malicious-user-can-delete-all-users-deposited-liqui_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missing_onlyVault_wipes_fee_data` (control, original code) | PASS: Bob's rows go from 5 to 0, his withdrawal reverts, 50,000 BPT stuck in the hook |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `wipe`; no row deleted, 0 BPT stuck |
| `test_patched_outsiderCannotWipeAndBobWithdraws` (attack step after the deposits) | PASS: outsider call reverts with `vault`, 5 rows remain, Bob withdraws 50,000 BPT |
| `test_patched_vaultCallbackStillTrimsRows` (functionality) | PASS: the vault's callback for 15,000 BPT pops one row and trims the next; Bob withdraws the remaining 35,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed hook. "Go to the fix" stops on the `onlyVault` check that rejects
the attacker's call.
