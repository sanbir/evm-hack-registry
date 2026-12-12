# Superform: A 1-wei SuperVault share transfer clones the sender's fulfilled-redeem state (maxWithdraw=

> **Vulnerability classes:** vuln/theft
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va.md -->

## Root cause

A 1-wei SuperVault share transfer clones the sender's fulfilled-redeem state (maxWithdraw=100) onto the recipient via _update, letting the attacker double-withdraw and drain 100 STOLEN-ASSET of another user's escrowed funds to the attacker EOA (escrow drained 200->0; victim's 100 claim left unbacked).

```solidity

// ─────────────────────────────────────────────────────────────────────────────
// VULNERABLE SuperVault: the ERC20 share token. `_update` is VERBATIM from the
// pre-fix audited source — it copies the sender's ENTIRE SuperVaultState onto
// the recipient on every real-user share transfer.
// ─────────────────────────────────────────────────────────────────────────────
```

## Why it's exploitable here

A 1-wei SuperVault share transfer clones the sender's fulfilled-redeem state (maxWithdraw=100) onto the recipient via _update, letting the attacker double-withdraw and drain 100 STOLEN-ASSET of another user's escrowed funds to the attacker EOA (escrow drained 200->0; victim's 100 claim left unbacked).

## Attack path

```mermaid
flowchart TD
  S0["SuperVault share token declared"]
  S1["Strategy holds redeem state"]
  S2["Wire vault to strategy and escrow"]
  S3["Transfer override clones redeem state"]
  S4["Fixed variant initializer"]
  H["A 1-wei SuperVault share transfer clones the sender's fulfilled-redeem"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L230** — SuperVault share token declared: Setup: `SuperVault` is an ERC20 share token, so every share transfer is routed through its `_update` override.
2. **L231** — Strategy holds redeem state: Setup: `strategy` records each holder's fulfilled-redeem state (like `maxWithdraw`) that the transfer bug will clone.
3. **L234** — Wire vault to strategy and escrow: Setup: `initialize` links the vault to its `strategy` and `escrow` contracts.
4. **L246** — Transfer override clones redeem state: Every share transfer runs `_update`, which wrongly copies the sender's fulfilled-redeem state onto the recipient.
5. **L264** — Fixed variant initializer: Setup: the patched variant's `initialize`, wiring strategy and escrow ahead of the corrected transfer guard.
6. **L269** — Mint shares to a holder: Setup: `mintShares` issues share tokens to a holder — a mint (`from==0`) the fix must exclude from state-cloning.
7. **L275** — Fixed guard skips mint/escrow legs: The patched check clones redeem state only for real holder-to-holder transfers, excluding zero-address and escrow legs.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A 1-wei SuperVault share transfer clones the sender's fulfilled-redeem state (maxWithdraw=100) onto the recipient via _update, letting the a**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Move only the cost-basis accumulators on a share transfer, never the redeem state.**
`SuperVault._update` no longer reads the sender's whole `SuperVaultState` and writes it over the
recipient's; it calls `strategy.moveAccumulatorOnTransfer(from, to, shares)`, which moves
`accumulatorShares` and `accumulatorCostBasis` pro-rata and never touches `pendingRedeemRequest`,
`maxWithdraw`, `averageRequestPPS` or `averageWithdrawPrice`. Nothing else changes (no storage,
interface or strategy change in the PoC file). This is the fix Superform shipped
([v2-periphery commit fa0332a3](https://github.com/superform-xyz/v2-periphery/commit/fa0332a37aef40cc4e8e633b2126e89b0fbfe0ce),
"fix: #1: stop state overwrite/clone on share transfer").

```diff
     function _update(address from, address to, uint256 value) internal override {
-        /// @dev Copy user state only between actual users, not to/from infrastructure contracts
+        /// @dev Move only accumulators pro-rata between actual users, not to/from infrastructure contracts
         if (from != address(0) && to != address(0) && to != address(escrow) && from != address(escrow)) {
-            ISuperVaultStrategy.SuperVaultState memory state = strategy.getSuperVaultState(from);
-            strategy.updateSuperVaultState(to, state); // @> VULN: overwrites recipient's whole SuperVaultState (clones maxWithdraw) on any share transfer
+            uint256 shares = value;
+            // Zero-value transfers are legal: treat as accounting no-op.
+            if (shares > 0) {
+                strategy.moveAccumulatorOnTransfer(from, to, shares);
+            }
         }
         super._update(from, to, value);
     }
```

**Why it stops the exploit.** The attack needs the 1-wei transfer to copy the sender's fulfilled
`maxWithdraw` (100) onto the attacker EOA, so the same claim can be paid twice from the shared
escrow. With the fix the transfer moves 1 share and 1 wei of cost basis, and the EOA's
`maxWithdraw` stays 0. The Exploit's own claim still pays its 100 back, but `claim(attacker EOA)`
reverts with `NOTHING_TO_CLAIM`, which rolls back the whole `run()`: the attacker EOA gets 0
STOLEN-ASSET (was 100) and the victim's 100 stay in escrow. The same change also closes the
finding's second scenario (a transfer overwriting another holder's fulfilled claim): the
recipient's redeem fields are never written.

**Provenance.** Spearbit's recommendation (Superform v2-periphery review, June 2025) was to split
`SuperVaultState` into a shares state (cost basis) and a redeem state. Superform's fix commit keeps
one struct and instead replaces the full-state copy in `_update` with
`moveAccumulatorOnTransfer`; the patch applies that `_update` change verbatim. The PoC's strategy
double already has a `moveAccumulatorOnTransfer` with the shipped semantics (clamp to the sender's
accumulator shares, pro-rata cost basis, redeem fields untouched), so only `SuperVault` changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va.sol](patch/src/test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va.sol);
[test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va_patch.sol](test/63075-malicious-actor-can-overwrite-others-user-state-via-1-wei-va_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_oneWeiTransferClonesMaxWithdraw_drainsEscrow` (control, original code) | PASS: the 1-wei transfer clones `maxWithdraw` 0 → 100; attacker EOA gets 100 STOLEN-ASSET, escrow 200 → 0, victim's 100 claim unbacked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NOTHING_TO_CLAIM`; step-by-step replay: EOA `maxWithdraw` stays 0, EOA gets 0, escrow keeps the victim's 100 and pays the victim in full |
| `test_patched_transferMovesCostBasisKeepsRecipientClaim` (functionality) | PASS: a 40-share transfer moves 40 of accumulator shares and cost basis; the recipient's own 50 claim is kept and both claims pay out exactly; a 0-value transfer is a no-op |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `moveAccumulatorOnTransfer`
call in `_update` that replaced the state copy.
