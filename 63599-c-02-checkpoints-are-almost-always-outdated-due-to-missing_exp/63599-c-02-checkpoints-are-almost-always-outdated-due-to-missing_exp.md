# StakeDAO: The strategy wrapper never overrides ERC20 _update

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing.md -->

## Root cause

The strategy wrapper never overrides ERC20 _update, so wrapper tokens moved by a plain transfer (standing in for a Morpho Blue collateral seizure) carry no checkpoint for the recipient; Bob's redeem then runs checkpoint.balance -= amount against a zero checkpoint, underflows and reverts permanently, locking 1000e18 wrapper tokens plus their underlying in the wrapper.

```solidity
    /// @notice Redeem wrapper tokens for underlying, decrementing the checkpoint.
    function redeem(uint256 amount) external {
        UserCheckpoint storage checkpoint = userCheckpoints[msg.sender];
        checkpoint.balance -= amount; // @> revert here due to underflow
        _burn(msg.sender, amount);
        underlying.transfer(msg.sender, amount);
```

## Why it's exploitable here

The strategy wrapper never overrides ERC20 _update, so wrapper tokens moved by a plain transfer (standing in for a Morpho Blue collateral seizure) carry no checkpoint for the recipient; Bob's redeem then runs checkpoint.balance -= amount against a zero checkpoint, underflows and reverts permanently, locking 1000e18 wrapper tokens plus their underlying in the wrapper.

## Attack path

```mermaid
flowchart TD
  S0["Transfer hook that skips checkpoints"]
  S1["Burn path, also checkpoint-blind"]
  S2["Plain transfer moves tokens uncheckpointed"]
  S3["Checkpoint's balance field"]
  S4["Subtract from a zero checkpoint"]
  H["The strategy wrapper never overrides ERC20 _update, so wrapper tokens "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L93** — Transfer hook that skips checkpoints: The ERC20 `_update` hook fires on every transfer but is never overridden to checkpoint the recipient, leaving `userCheckpoints` stale — the core gap.
2. **L110** — Burn path, also checkpoint-blind: Setup: internal `_burn` reduces a holder's balance without touching their checkpoint, part of the same missing bookkeeping.
3. **L119** — Plain transfer moves tokens uncheckpointed: A standard `transferFrom` (standing in for a Morpho Blue collateral seizure) hands wrapper tokens to a recipient who gets no checkpoint entry.
4. **L138** — Checkpoint's balance field: The `balance` field inside each `UserCheckpoint`; for a transfer recipient it stays zero because no transfer path ever sets it.
5. **L160** — Subtract from a zero checkpoint: Root cause: redeem does `checkpoint.balance -= amount` against a recipient whose checkpoint was never written, underflowing and reverting forever.
6. **L162** — Payout that never executes: The underlying would be returned here, but the line-160 underflow reverts first, so the 1000e18 tokens and their underlying stay locked.
7. **L182** — The per-user checkpoint mapping: Setup: `userCheckpoints` maps each address to its checkpoint; recipients of raw transfers never get an entry, which is what breaks redeem.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **The strategy wrapper never overrides ERC20 _update, so wrapper tokens moved by a plain transfer (standing in for a Morpho Blue collateral se**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Override _update so every transfer moves the sender's checkpoint to the recipient.**
`StrategyWrapper` now overrides the ERC20 `_update` hook. On a transfer (sender and recipient
both non-zero) it subtracts the amount from the sender's `userCheckpoints` balance and adds it
to the recipient's; mint and burn stay checkpointed in `deposit` and `redeem`. Storage layout,
constructor and external interface are unchanged.

```diff
         underlying.transfer(msg.sender, amount);
     }
 
-    // NOTE: `_update` is intentionally NOT overridden here — this is the bug.
-    // A plain `transfer` therefore moves `_balances` but never creates or moves
-    // a checkpoint for the recipient.
+    /// @notice FIX: every transfer moves the checkpoint with the tokens. Mint and
+    ///         burn are checkpointed in deposit / redeem, so only transfers sync here.
+    function _update(address from, address to, uint256 value) internal override {
+        super._update(from, to, value);
+        if (from != address(0) && to != address(0)) {
+            userCheckpoints[from].balance -= value;
+            userCheckpoints[to].balance += value;
+        }
+    }
 }
```

**Why it stops the exploit.** The lock needs Bob to hold wrapper tokens with a zero checkpoint.
With the override, Alice's transfer of 1000e18 moves her checkpoint balance (1000e18 → 0) to
Bob (0 → 1000e18), so Bob's `redeem(1000e18)` subtracts from 1000e18 instead of 0, burns his
tokens and pays him 1000e18 underlying. The PoC's own `require(bobRedeemReverted, ...)` then
fails, so `run()` reverts with `expected Bob redeem to revert (checkpoint underflow)` and no
LOCKED-STRATEGY-TOKEN reaches the sink. The sender also loses the checkpoint for tokens she
gave away, so she can no longer redeem them a second time.

**Provenance.** This is Pashov Audit Group's recommendation for C-02 ("Override `_update`
function and update checkpoints in there",
[report](https://github.com/pashov/audits/blob/master/team/md/StakeDAO-security-review_2025-07-21.md)),
and the same override the PoC uses in its `StrategyWrapperFixed` control. StakeDAO marked the
finding Acknowledged. The deployed StakeDAO `StrategyWrapper` (verified source behind
`MonolithicCurveMorphoMarketFactory`,
[0xf863…b7B80f](https://etherscan.io/address/0xf863337EE1a65Ec8c95392c8Aaa8eDEd86b7B80f#code))
took another route: `transfer`/`transferFrom` revert unless the caller is the lending protocol,
and a liquidator must call `claimLiquidation(liquidator, victim, amount)` to move the checkpoint
balance before withdrawing. That design depends on a lending protocol and an extra call that this
model (a plain holder-to-holder transfer followed by `redeem`) does not have, so the patch
follows the audit recommendation. Unlike the real contract, this model has no reward accrual;
a production override would also settle both parties' rewards before moving the balance.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing.sol](patch/src/test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing.sol);
[test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing_patch.sol](test/63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing_patch.sol)
runs the same `Exploit` against it.

```bash
cd 63599-c-02-checkpoints-are-almost-always-outdated-due-to-missing_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_missingUpdateOverride_locksTransferredTokens` (control, original code) | PASS: Bob's redeem reverts; he keeps 1000e18 unredeemable wrapper tokens and 1000e18 underlying stays in the wrapper |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `expected Bob redeem to revert (checkpoint underflow)`; replaying the same steps, Bob's checkpoint is 1000e18, his redeem succeeds and returns 1000e18 underlying, 0 left in the wrapper |
| `test_patched_partialTransferBothHoldersRedeem` (functionality) | PASS: after a 400e18 transfer the checkpoints are 600e18 / 400e18, equal to the balances; Alice cannot redeem 1000e18; both redeem their share and the wrapper is emptied |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed wrapper. "Go to the fix" shows the line where the transfer adds
the moved amount to Bob's checkpoint.
