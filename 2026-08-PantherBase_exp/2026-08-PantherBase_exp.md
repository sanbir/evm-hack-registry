# Panther Protocol (Base): unopposed self-answered governance proposal captures the Safe

<!-- source-defihacklabs: https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209 (PantherBase_exp.sol) -->
<!-- defihacklabs-sol: https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-08/PantherBase_exp.sol -->

> **Vulnerability classes:** vuln/logic · vuln/access-control

> **Reproduction:** a self-contained, faithful reconstruction of the incident's core
> bug — local deploy, **no fork** — both gates green (registry `forge test` PASS +
> browser Playground `VERDICT: PASS`). Basis: [DeFiHackLabs PR #1209](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209)
> ([`PantherBase_exp.sol`](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-08/PantherBase_exp.sol), the upstream fork replay).

---

## Key info

| | |
|---|---|
| **Loss** | ~5.12M ZKP moved (pre-launch, no user funds lost) |
| **Chain** | Base |
| **Vulnerable contract** | `0xce01759b…` (Finding #2026: RealityModule) |
| **Bug class** | Finding #2026: RealityModule |

---

## Root cause

The Zodiac Reality.eth governance module allows a fully permissionless path with no safeguard against an unopposed self-answered proposal: anyone can (1) submit a governance proposal, (2) bond a yes answer to their OWN proposal, and (3) execute it once finalized. No competing no bond is required inside the challenge window, so an unopposed self-answer finalizes after the 12h timeout and executes - capturing the fund-holding Safe's authority to move ~5.12M ZKP to the attacker. No code bug and no stolen key; the missing safeguard is that the Reality.eth module was not disabled while there was no active governance proposal.

```solidity
    // @> VULN: anyone can bond a "yes" answer to their OWN question; there is no
```

## Why it's exploitable here

The Zodiac Reality.eth governance module allows a fully permissionless path with no safeguard against an unopposed self-answered proposal: anyone can (1) submit a governance proposal, (2) bond a yes answer to their OWN proposal, and (3) execute it once finalized. No competing no bond is required inside the challenge window, so an unopposed self-answer finalizes after the 12h timeout and executes - capturing the fund-holding Safe's authority to move ~5.12M ZKP to the attacker. No code bug and no stolen key; the missing safeguard is that the Reality.eth module was not disabled while there was no active governance proposal.

## Attack path

```mermaid
flowchart TD
  S0["Permissionless proposal"]
  S1["Self-answer 'yes'"]
  S2["Unopposed self-answer finalizes"]
  S3["Execution captures the avatar"]
  S4["Governance module boundary"]
  H["The Zodiac Reality.eth governance module allows a fully "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **L83** — Permissionless proposal: Anyone can submit a governance question to the Reality.eth / Zodiac module.
2. **L91** — Self-answer 'yes': The attacker bonds a 'yes' answer to their OWN proposal.
3. **L92** — Unopposed self-answer finalizes: Root cause: no safeguard requires a competing bond or an active proposal, so an unopposed self-answer simply finalizes after the 12h timeout.
4. **L95** — Execution captures the avatar: Once finalized, executeProposal runs the attacker's arbitrary call on the fund-holding Safe.
5. **L102** — Governance module boundary: The module is the only caller the Safe trusts - capturing it captures the funds.
6. **L108** — Exploit driver: The reproduction proposes, self-answers, advances past the timeout and executes.
7. **L113** — Setup: the fund-holding Safe: Setup: the pre-launch Safe holds the governance-controlled ZKP.
8. **L116** — Setup: capture accounting: Setup: the exploit tracks the ZKP it moves out of the Safe.

## Fix

**Keep the Reality module disabled unless governance has an active proposal.** `RealityModule`
gets an `enabled` switch that only its avatar (the Safe, i.e. governance) can flip, and
`executeProposal` requires it. Proposing and answering stay permissionless and unchanged; the
new `bool` is appended after the last state variable, so the existing layout is untouched.

```diff
     function _now() internal view returns (uint256) { return nowTs == 0 ? block.timestamp : nowTs; }
+    // FIX: the module is off unless governance (the avatar) switches it on for an active proposal
+    bool public enabled;
+    function setEnabled(bool on) external { require(msg.sender == address(avatar), "only avatar"); enabled = on; }
 
     constructor(Safe _avatar) { avatar = _avatar; }
@@
     function executeProposal(uint256 id, address to, bytes calldata data) external {
         Q storage q = questions[id];
+        require(enabled, "module disabled"); // FIX: nothing executes while no governance proposal is active
         require(q.answerYes && _now() >= q.finalizeAt && !q.executed, "not finalized");
         q.executed = true;
         avatar.execTransactionFromModule(to, data); // capture the fund-holding avatar's authority
     }
```

**Why it stops the exploit.** The attack still asks a question, answers "yes" to it and lets
the 12h timeout pass with no "no" bond, so the answer finalizes as before. But nobody in
governance had switched the module on, because there was no active proposal, so
`executeProposal` reverts with `module disabled` before it reaches
`execTransactionFromModule`. The revert unwinds `run()`: the Safe keeps all 5,120,000 ZKP and
the attacker gets nothing. The attacker cannot switch the module on itself: `setEnabled` only
accepts calls from the avatar.

**Provenance.** Panther's statement, relayed by
[DefimonAlerts](https://x.com/DefimonAlerts/status/2085673531409400047) and quoted in the
DeFiHackLabs write-up of the incident
([PR #1205](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1205)), names the cause: the
Base Safe's Reality module lacked a safeguard, present on Panther's other deployments, that
disables the module when there is no active governance proposal. The response was operational
(the proxies were restored); the code form of that safeguard is ours. On the real Safe the same
effect comes from `disableModule` / `enableModule` by the Safe's owners; the reproduction's
`Safe` has no owner path, so the switch lives in the module and is restricted to the avatar.
(The upstream DeFiHackLabs PoC was added in PR #1205, not #1209 as linked above, and has since
been removed from DeFiHackLabs `main`.)

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/2026-08-PantherBase.sol](patch/src/test/2026-08-PantherBase.sol);
[test/2026-08-PantherBase_patch.sol](test/2026-08-PantherBase_patch.sol) runs the same
`Exploit` against it. Besides the fix, the patched copy only replaces the non-ASCII dashes in
its comments with `-`, so that the Playground's line markers line up with the source.

```bash
cd 2026-08-PantherBase_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unopposedSelfAnswer_capturesGovernance` (control, original code) | PASS: 5,120,000 ZKP moved from the Safe to the attacker |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `module disabled`; the Safe keeps 5,120,000 ZKP, attacker 0 |
| `test_patched_onlyAvatarCanEnable` (attacker cannot turn it on) | PASS: `setEnabled(true)` from a non-avatar reverts with `only avatar` |
| `test_patched_activeProposalStillExecutes` (governance still works) | PASS: with the module enabled, a finalized proposal pays a 1,000 ZKP grant once; after it is disabled again a second finalized proposal reverts with `module disabled` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the `require(enabled)` check that
now reverts.

## PoC

Registry (Foundry, local deploy — faithful reconstruction + harm-asserting test):

```bash
cd 2026-08-PantherBase_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the
harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc`
**VERDICT: PASS**).

## Sources

- **Basis / upstream PoC:** [DeFiHackLabs PR #1209 — PantherBase_exp.sol](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-08/PantherBase_exp.sol) (fork replay of the on-chain tx).
- DeFiHackLabs incident collection: [SunWeb3Sec/DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs).
