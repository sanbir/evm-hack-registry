# IQ AI — Adversary can win proposals with voting power as low as 4%

> **Vulnerability classes:** quorum-supply-drift · governance-voting-power-snapshot · governance/proposal-manipulation

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as_exp.sol](test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.md -->
<!-- date: 2025-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — malicious proposal executes with only 4% of supply (comment claimed 25%) |
| **Protocol** | IQ AI — `TokenGovernor` |
| **Vulnerable code** | `GovernorVotesQuorumFraction(4)` with OZ denominator 100 → 4% quorum |
| **Bug class** | Quorum misconfiguration / comment-vs-code (treated as 4% effective quorum) |
| **Finding** | Code4rena 2025-01-iq-ai · #50064 · H-01 · reporter **DoD4uFN** |
| **Report** | [code4rena.com/reports/2025-01-iq-ai](https://code4rena.com/reports/2025-01-iq-ai) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.md) |
| **Status** | Judge maintained High (Agent ownership / LP risk on low-cap agent tokens). |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Constructor sets `GovernorVotesQuorumFraction(4)` with comment "quorum is 25% (1/4th)".
2. OZ `quorumDenominator()` defaults to **100**, so quorum = `supply * 4 / 100` = **4%**.
3. Attacker with 4% of votes meets quorum alone and can execute proposals (e.g. Agent takeover).
4. Fix: `GovernorVotesQuorumFraction(25)`.

---

## The vulnerable code

```solidity
// constructor:
quorumNumeratorValue = 4; // claimed 25% (1/4th) — wrong for denominator 100

function quorum(uint256) public view returns (uint256) {
    // @> VULN: numerator 4 / denominator 100 ⇒ 4% (intended 25%)
    return (token().getPastTotalSupply(t) * quorumNumerator(t)) / quorumDenominator();
}
```

---

## Root cause

Misread of OZ quorum fraction API: `4` means 4%, not "1/4". Comment documents the intended 25% but code ships 4%.

---

## Preconditions

- Attacker holds ≥ 4% of voting power (delegated).
- Other holders do not vote against (or lack voting power at snapshot).

---

## Attack walkthrough

1. Whale holds 100M supply; attacker gets 4M (4%) and self-delegates.
2. `governor.quorum() == 4M`.
3. Attacker proposes Agent `takeover`, votes For, executes — succeeds.
4. With true 25% quorum (25M), the same 4% vote would fail.

---

## Diagrams

```mermaid
flowchart TD
    A["GovernorVotesQuorumFraction 4"] --> B["denominator = 100"]
    B --> C["quorum = 4% of supply"]
    C --> D["Attacker holds 4%"]
    D --> E["propose + vote + execute"]
    E --> F["Agent takeover succeeds"]
    G["Intended 25%"] -.->|would block| E
```

---

## Impact

Low-cap agent tokens can have multiple 4% holders; governance of Agent (holding LP) is capturable far below the documented 25% threshold.

---

## Taxonomy

- `genome: quorum-supply-drift`, `governance-voting-power-snapshot`, `governance/proposal-manipulation`
- `severity/high` · `sector/governance` · `platform/code4rena`

---

## Fix

**Set the quorum numerator to 25 so quorum is the documented 25% of supply.** `TokenGovernor`'s
constructor stores 25 instead of 4 in `quorumNumeratorValue`. In the real contract this is
`GovernorVotesQuorumFraction(25)`. `quorum()` and the denominator of 100 are unchanged, and so
are the storage layout and the interface. The other changed lines are comments.

```diff
     constructor(VotesToken _token, VictimAgent _agent) {
         token = _token;
         agent = _agent;
-        // GovernorVotesQuorumFraction(4) // comment claimed: quorum is 25% (1/4th) of supply
-        // OZ denominator defaults to 100, so this is 4% — not 25%.
-        quorumNumeratorValue = 4;
-        // FIX: quorumNumeratorValue = 25;
+        // GovernorVotesQuorumFraction(25) // quorum is 25% (1/4th) of supply
+        // OZ denominator defaults to 100, so the numerator for 25% is 25.
+        quorumNumeratorValue = 25; // FIX: was 4, i.e. a 4% quorum
+        // (the documented 25% quorum, as the code comment intended)
     }
 
     function quorum(uint256 /*timepoint*/) public view returns (uint256) {
-        // @> VULN: numerator 4 / denominator 100 ⇒ 4% quorum (intended 25% per comment)
+        // numerator 25 / denominator 100 ⇒ 25% quorum (FIX: was 4 ⇒ 4%)
         return (token.getPastTotalSupply(0) * quorumNumeratorValue) / quorumDenominator();
     }
```

**Why it stops the exploit.** The attack relies on its 4M delegated votes (4% of the 100M supply)
being the whole quorum. With the fix `quorum()` returns 25M. The PoC's `run()` requires the
quorum to equal 4% of supply, so it reverts with `quorum is 4%`. No takeover proposal is created
and the Agent is not taken over. If the attacker proposes and votes anyway, `execute()` reverts
with `quorum` because 4M is less than 25M. A holder with 25% of supply can still pass a proposal.

**Provenance.** This is the recommended mitigation of Code4rena 2025-01 IQ AI H-01
([report](https://code4rena.com/reports/2025-01-iq-ai)): `GovernorVotesQuorumFraction(25)`.
IQ AI disputed the finding as a stale comment. The report links no fix PR for H-01, and H-01 is
not in the mitigation-review scope. The PoC's governor keeps the numerator in
`quorumNumeratorValue`, so the patch sets it there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.sol](patch/src/test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.sol);
[test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as_patch.sol](test/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attackLowQuorum` (control, original code) | PASS: quorum 4M, attacker's 4M votes execute `takeover()` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: quorum 25M; `run()` reverts with `quorum is 4%`; no proposal, Agent not taken over |
| `test_patched_fourPercentCannotExecuteTakeover` (attack steps without the PoC's checks) | PASS: 4M votes, proposal created, `execute()` reverts with `quorum`; Agent not taken over |
| `test_patched_quarterOfSupplyStillExecutes` (functionality) | PASS: a 25% holder (25M votes) proposes, votes and executes |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed governor. "Go to the fix" stops on `quorum()`, which now returns
25M.

---

## Sources

- [AuditVault finding #50064](https://github.com/Auditware/AuditVault/blob/main/findings/50064-h-01-adversary-can-win-proposals-with-voting-power-as-low-as.md)
- [Code4rena report 2025-01-iq-ai](https://code4rena.com/reports/2025-01-iq-ai)
- Repo: [code-423n4/2025-01-iq-ai](https://github.com/code-423n4/2025-01-iq-ai) · `src/TokenGovernor.sol` L55
- OZ: `GovernorVotesQuorumFraction` v5.2.0 L62–L74
