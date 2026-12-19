# EigenLayer — impossible to slash queued withdrawals containing a malicious strategy (misplaced ++i)

> **Vulnerability classes:** vuln/logic/loop-increment-misplacement · vuln/dos/unslashable-withdrawal · vuln/loss-of-funds/slashing-evasion

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp.sol](test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an adversary creates a queued withdrawal containing a malicious strategy that can NEVER be slashed; the shares escape slashing and the withdrawal can later be completed |
| **Protocol** | [EigenLayer](https://www.eigenlayer.xyz) — restaking (StrategyManager slashing / withdrawal queue) |
| **Vulnerable code** | `StrategyManager.slashQueuedWithdrawal` — the `++i` increment nested inside the loop's `else` branch |
| **Bug class** | Misplaced loop increment: `indicesToSkip` is silently ignored |
| **Finding** | Code4rena — EigenLayer, 2023-04 · #20057 · reporter **volodya** |
| **Report** | [code4rena.com/reports/2023-04-eigenlayer](https://code4rena.com/reports/2023-04-eigenlayer) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Reproduced here as a standalone local PoC. Confirmed by EigenLayer; judge agreed HIGH. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps the
vulnerable `slashQueuedWithdrawal` loop verbatim and replaces the surrounding
withdrawal-root / frozen-operator / EigenPod machinery (irrelevant to the loop bug)
with minimal faithful mocks: a benign strategy that pays out its underlying 1:1 on
withdraw, and a malicious strategy whose `withdraw` always reverts.

---

## TL;DR

1. `slashQueuedWithdrawal(recipient, queuedWithdrawal, tokens, indicesToSkip)` lets the
   owner **skip** strategies in a queued withdrawal — designed so that a malicious
   strategy (whose `withdraw` reverts) can be skipped while the rest are slashed.
2. The loop's `++i` is nested **inside the `else` branch**. When index `i` is in
   `indicesToSkip`, only `indicesToSkipIndex` advances — `i` stays put.
3. Next iteration: `i` is unchanged but `indicesToSkipIndex` moved on, so the skip
   condition is now false → the `else` runs and `strategies[i].withdraw()` is called
   on the strategy that was supposed to be skipped.
4. The `indicesToSkip` parameter is therefore **completely ignored**. A benign
   strategy the owner asked to skip is slashed anyway; a **malicious** strategy makes
   the whole slash **revert**, so the queued withdrawal can **never** be slashed.
5. The adversary parks funds behind a reverting strategy, defeats the slasher, and
   later completes the withdrawal — recovering funds that should have been slashed.

---

## The vulnerable code

`StrategyManager.slashQueuedWithdrawal` (loop copied verbatim; the `@>` line is the bug):

```solidity
uint256 indicesToSkipIndex = 0;
uint256 strategiesLength = queuedWithdrawal.strategies.length;
for (uint256 i = 0; i < strategiesLength;) {
    // check if the index i matches one of the indices specified in the `indicesToSkip` array
    if (indicesToSkipIndex < indicesToSkip.length && indicesToSkip[indicesToSkipIndex] == i) {
        unchecked { ++indicesToSkipIndex; }
    } else {
        if (queuedWithdrawal.strategies[i] == beaconChainETHStrategy) {
            _withdrawBeaconChainETH(queuedWithdrawal.depositor, recipient, queuedWithdrawal.shares[i]);
        } else {
            // tell the strategy to send the appropriate amount of funds to the recipient
            queuedWithdrawal.strategies[i].withdraw(recipient, tokens[i], queuedWithdrawal.shares[i]);
        }
        unchecked {
            ++i;   // @> VULN: increment lives INSIDE the else — a skipped index never advances `i`
        }
    }
}
```

Because `++i` only runs on the non-skipped path, an index that is skipped is
re-visited on the next iteration with `i` unchanged, the skip condition now false, and
the strategy is processed anyway.

---

## Root cause

The developer intended `++i` to run every iteration but placed it inside the `else`
block alongside the withdraw call. Solidity's `for (…;)` has no built-in increment, so
a skipped iteration leaves `i` frozen. The result is that `indicesToSkip` — the exact
mechanism meant to let owners route around a malicious strategy — is a no-op.

## Attack walkthrough

From [output.txt](output.txt):

**Part 1 (proves the skip is ignored, and the `++i` line executes):**
1. A queued withdrawal holds one **benign** strategy funded with `1e18`.
2. The owner calls `slashQueuedWithdrawal` with `indicesToSkip = [0]` — the only
   strategy, so *nothing* should be withdrawn.
3. Due to the bug, `strategies[0].withdraw()` runs anyway and the recipient receives
   the full `1e18`. **The skip was ignored.**

**Part 2 (proves the real-world consequence):**
4. A queued withdrawal holds one **malicious** strategy (`withdraw` reverts).
5. The owner calls `slashQueuedWithdrawal` with `indicesToSkip = [0]`, correctly naming
   the malicious strategy to skip.
6. The ignored skip forces `malicious.withdraw()` to run → the entire slash **reverts**.
   The queued withdrawal can **never** be slashed and its `5e18` shares are untouched.

**HARM:** slashing is defeated. A malicious strategy embedded in a withdrawal queue
makes that queue permanently un-slashable; the adversary later completes the
withdrawal and keeps funds that should have been burned.

## Diagrams

```mermaid
flowchart TD
    A["slashQueuedWithdrawal indicesToSkip=[0]"] --> B{"i in indicesToSkip?"}
    B -- "yes: i=0" --> C["++indicesToSkipIndex only; i NOT advanced"]
    C --> D{"next pass: i=0 still, skip index past end -> condition false"}
    D --> E["else branch: strategies[0].withdraw called"]
    E --> F{"strategy malicious?"}
    F -- no --> G["skipped strategy slashed anyway -> skip ignored"]
    F -- "yes: withdraw reverts" --> H["whole slash REVERTS -> queue un-slashable"]
    E --> I["++i finally runs (inside else)"]
```

```mermaid
sequenceDiagram
    participant O as Owner
    participant M as StrategyManager
    participant S as Strategy (skipped)
    O->>M: slashQueuedWithdrawal(recipient, qw, tokens, indicesToSkip=[0])
    Note over M: i=0 matches skip -> only indicesToSkipIndex++ (i frozen)
    Note over M: next pass i=0, skip condition false -> else branch
    M->>S: withdraw(recipient, token, shares)  // strategy that should be SKIPPED
    Note over M: ++i runs only now (inside else)
    Note over O,S: benign -> slashed anyway#59; malicious -> revert -> un-slashable
```

## Remediation

Move `++i` out of the `else` branch so the counter advances on every iteration:

```diff
        } else {
            ...
            queuedWithdrawal.strategies[i].withdraw(recipient, tokens[i], queuedWithdrawal.shares[i]);
-           unchecked { ++i; }
        }
+       unchecked { ++i; }
    }
```

## Fix

**Advance the slash loop counter on every iteration.** `++i` in `slashQueuedWithdrawal` now runs after the if/else, so a skipped index still advances `i`. That is the only change: the storage layout and the function signature stay as they are. This is the fix EigenLayer shipped ([commit 2cbb4ee](https://github.com/Layr-Labs/eigenlayer-contracts/commit/2cbb4ee5f729a262dde0785a122422022d6f8132)).

```diff
                 } else {
                     // tell the strategy to send the appropriate amount of funds to the recipient
                     queuedWithdrawal.strategies[i].withdraw(recipient, tokens[i], queuedWithdrawal.shares[i]);
                 }
-                unchecked {
-                    ++i; // @> VULN: increment is INSIDE the else — a skipped index never advances `i`, so the "skip" is ignored and the strategy is withdrawn anyway (or reverts if malicious)
-                }
             }
+            unchecked {
+                ++i; // FIX: advance on every iteration, including a skipped index (EigenLayer H-205)
+            }
         }
```

**Why it stops the exploit.** `run()` passes `indicesToSkip = [0]` for a one-strategy queue holding 1e18. The skip branch matches, `withdraw` is not called, and `++i` still moves `i` from 0 to 1, so the loop ends. The recipient's balance stays 0, `skipWasIgnored` is false, and `require(skipWasIgnored)` reverts with `indicesToSkip NOT ignored - bug absent`. The call rolls back: the benign strategy still holds 1e18 shares and the malicious strategy still holds 5e18. Called directly, the same manager slashes a queue of `[benign, malicious, benign]` with `indicesToSkip = [1]`: both benign strategies pay (2e18) and the malicious strategy's 5e18 shares are left in place, because its `withdraw` is never called.

**Provenance.** Siddhartha Jagannath (Sidu28), who confirmed [Code4rena issue 205](https://github.com/code-423n4/2023-04-eigenlayer-findings/issues/205), committed this brace move on 2023-05-11 (`H-205: relocated incrementor for slashQueuedWithdrawal loop`). The finding's recommended mitigation is the same diff. The patch applies it to this reduction's loop.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.sol](patch/src/test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.sol);
[test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_patch.sol](test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_slash_ignores_indicesToSkip_and_cannot_slash_malicious` (control, original code) | PASS: the skip is ignored and the recipient receives 1e18; the malicious slash reverts and 5e18 shares stay |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `indicesToSkip NOT ignored - bug absent`; recipient balance 0, benign shares 1e18, malicious shares 5e18 |
| `test_patched_skipLetsSlashContinue` (functionality) | PASS: an empty skip pays 1e18; skipping the middle strategy pays the two neighbors 2e18 and leaves the malicious shares at 5e18; skipping the only strategy pays 0; an unskipped malicious strategy still reverts. Recipient ends at 3e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the `++i` that now runs after the skip branch.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp
forge test -vvv
# Fully local — no fork, no RPC, no anvil_state required.
# Expected: test PASSES — skip ignored (recipient gets the skipped strategy's funds)
#           AND slash of a malicious-strategy queue reverts (shares un-slashable).
```

PoC source: [test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp.sol](test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp.sol)
— the verbatim vulnerable loop plus a two-part demonstration and a forge-std driver.

> Note: the 1:1 share→token payout and the reverting-strategy mock are reduced-model
> stand-ins for EigenLayer's StrategyBase and an arbitrary malicious strategy (the real
> system's withdrawal-root/frozen-operator machinery is out of scope). The magnitudes
> validate the model; the loop bug and the verbatim vulnerable `++i` line are faithful.

---

*Reference: finding **#20057** ([H-02]) by **volodya** in the [Code4rena EigenLayer contest (Apr 2023)](https://code4rena.com/reports/2023-04-eigenlayer) · curated by [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.md)*
