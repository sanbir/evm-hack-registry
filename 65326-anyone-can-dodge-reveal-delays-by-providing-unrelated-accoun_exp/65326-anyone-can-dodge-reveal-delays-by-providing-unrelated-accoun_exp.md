# Statusl: An insider slasher dodges the commit-reveal delay queue by committing against an unused

> **Vulnerability classes:** vuln/locked-funds · vuln/unfair-mint · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun.md -->

## Root cause

An insider slasher dodges the commit-reveal delay queue by committing against an unused, unrelated account (0-delay revealStartTime) and revealing in the same block, minting the 1-token slashing reward to the attacker EOA that the honest, delay-abiding slasher should have received.

```solidity
        }

        delete slashCommitments[account][hash];
        slash(privateKey, rewardRecipient); // @> pays out without ever checking account == members[poseidonHash(privateKey)] — an unrelated account skips the reveal-delay queue
    }

```

## Why it's exploitable here

An insider slasher dodges the commit-reveal delay queue by committing against an unused, unrelated account (0-delay revealStartTime) and revealing in the same block, minting the 1-token slashing reward to the attacker EOA that the honest, delay-abiding slasher should have received.

## Attack path

```mermaid
flowchart TD
  S0["Identity commitment index"]
  S1["Commitment reveal-time mapping"]
  S2["slashReveal discloses the slash"]
  S3["Zero reveal-time bypasses delay"]
  S4["Slash mints reward, no delay"]
  H["An insider slasher dodges the commit-reveal delay queue by committing "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L107** — Identity commitment index: Setup: counter tracking registered identity commitments.
2. **L111** — Commitment reveal-time mapping: Setup: maps each account+hash to its `revealStartTime`, the moment its slash reveal becomes valid.
3. **L146** — slashReveal discloses the slash: Setup: `slashReveal` is the second step that reveals a committed slash and pays the reward.
4. **L158** — Zero reveal-time bypasses delay: Branches on `revealStartTime == 0`; committing against an unused, unrelated account leaves it zero so no delay applies.
5. **L167** — Slash mints reward, no delay: Root cause: reaches `slash()` and pays the reward without enforcing the reveal delay, since the commit was bound to an unrelated, same-block-revealable account.
6. **L171** — Internal slash pays recipient: Setup: `slash()` burns the target and mints the slashing reward to `rewardRecipient`.
7. **L196** — Define SLASHER_ROLE constant: Setup: the `SLASHER_ROLE` identifier gating who may slash.

## Fix

**Require the committed account to be the member being slashed.** `slashReveal()` now resolves
the member that owns the revealed private key itself and reverts `RLN__InvalidCommitment` unless
that member's address is the `account` the commitment was stored under. The internal `slash()`
helper is inlined into `slashReveal()` and removed. Storage layout and the external interface
stay the same. This is the fix Status shipped
([commit 62021fc](https://github.com/status-im/status-network-monorepo/commit/62021fce4df10101598e02004049d7a14e7f2d00)).

```diff
         }
 
         delete slashCommitments[account][hash];
-        slash(privateKey, rewardRecipient); // @> pays out without ever checking account == members[poseidonHash(privateKey)] — an unrelated account skips the reveal-delay queue
-    }
 
-    // ---- faithful model of the pre-fix internal `_slash` (reward payout) ----
-    function slash(bytes32 privateKey, address rewardRecipient) internal {
         uint256 identityCommitment = poseidonHasher.hash(uint256(privateKey));
         User memory member = members[identityCommitment];
         if (member.userAddress == address(0)) {
             revert RLN__MemberNotFound();
         }
+
+        // FIX: the account slashed must match the account used during the commit phase,
+        // otherwise a slasher can commit against an unused account to skip the queue.
+        if (account != member.userAddress) {
+            revert RLN__InvalidCommitment();
+        }
+
         karma.slash(member.userAddress, rewardRecipient);
         delete members[identityCommitment];
     }
```

**Why it stops the exploit.** The attack commits `hash(PK, ATTACKER)` against `0xBEEF`, an
account nobody has used, so its reveal time is the current block and the reveal-delay queue on
Bob (`0xB0B0`) does not apply. With the fix, the reveal hashes the private key, finds Bob, and
compares him with `0xBEEF`: they differ, so it reverts `RLN__InvalidCommitment` before
`karma.slash` runs. The revert unwinds `run()`: no SLASH-REWARD is minted (the vulnerable run pays
the attacker 1 token) and Bob stays registered for the slashers queued on his real account.

**Provenance.** Cyfrin recommended validating `account` against `members[poseidonHash(privateKey)]`
at reveal time; Status did exactly that in commit 62021fc by inlining `_slash()` into
`slashReveal()` and adding the `account != member.userAddress` check. The patch applies the same
change to the PoC's `RLN`, whose `slash()` stands for `_slash()`. The commit's `MemberSlashed`
event is left out because the reproduction has no events.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun.sol](patch/src/test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun.sol);
[test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun_patch.sol](test/65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unrelatedAccount_dodgesRevealDelay_claimsReward` (control, original code) | PASS: the attacker reveals against `0xBEEF` in the same block and receives the 1 SLASH-REWARD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RLN__InvalidCommitment`; 0 SLASH-REWARD minted, Bob still registered |
| `test_patched_honestSlashOnTrueAccountPays` (functionality) | PASS: the first slasher committing against Bob reveals at once, is paid 1 token, Bob is slashed |
| `test_patched_queuedSlasherRevealsAfterDelay` (functionality) | PASS: a second commit on Bob reverts `RLN__RevealWindowNotStarted` until the 1-hour window opens, then pays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `RLN`. "Go to the fix" stops on the account check in
`slashReveal()` that now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 65326-anyone-can-dodge-reveal-delays-by-providing-unrelated-accoun_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **An insider slasher dodges the commit-reveal delay queue by committing against an unused, unrelated account (0-delay revealStartTime) and rev**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
