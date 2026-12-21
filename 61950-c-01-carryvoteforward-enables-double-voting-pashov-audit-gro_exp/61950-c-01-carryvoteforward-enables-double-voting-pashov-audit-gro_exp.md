# carryVoteForward() enables double voting

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 61950 -->

## Root cause

carryVoteForward casts votes for the next period but never sets voted[tokenId]=true, so checkPeriodVoted stays false and the notVoted guard is bypassed - the attacker splits the still-unvoted NFT and votes again, double-counting 100e18 of voting weight.

```solidity
        // deposit votes to next period
        _vote(nextPeriod, _tokenId, _poolList, _weightList); // @> VULN (this line)
```

## Why it's exploitable here

carryVoteForward casts votes for the next period but never sets voted[tokenId]=true, so checkPeriodVoted stays false and the notVoted guard is bypassed - the attacker splits the still-unvoted NFT and votes again, double-counting 100e18 of voting weight.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Step"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["carryVoteForward casts votes for the next period but never s"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L46** — Step: Executes `uint256 public currentPeriod;`
2. **L55** — Step: Executes `for (uint256 i; i < pools.length; i++) {`
3. **L64** — Step: Executes `function vote(uint256 _tokenId, address[] calldata pools, uint256[] calldata weights) external {`
4. **L71** — Step: Executes `function seedFromPeriod(uint256 _fromPeriod, uint256 _tokenId, address pool, uint256 weight) external {`
5. **L79** — Step: Executes `Period storage ps = period[_fromPeriod];`
6. **L87** — Step: Executes `address _gauge = gauge[_poolList[i]];`
7. **L92** — Vulnerable line: Executes `_vote(nextPeriod, _tokenId, _poolList, _weightList);`

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Mark the token voted when carryVoteForward recasts its votes.** `carryVoteForward()` now
sets `period[nextPeriod].voted[_tokenId] = true` before depositing the previous period's
votes, the same flag `vote()` already writes. Storage layout and the external interface
are unchanged.

```diff
         }
 
+        period[nextPeriod].voted[_tokenId] = true; // FIX: mark the token voted for nextPeriod, as vote() does
         // deposit votes to next period
-        _vote(nextPeriod, _tokenId, _poolList, _weightList); // @> VULN: casts votes for nextPeriod but never sets period[nextPeriod].voted[_tokenId]=true, so checkPeriodVoted stays false and the notVoted guard is bypassed
+        _vote(nextPeriod, _tokenId, _poolList, _weightList);
     }
 }
```

**Why it stops the exploit.** The run carries 100e18 forward, then checks that
`checkPeriodVoted(1, tokenId)` is still false so it can `split()` and vote again. With the
flag set, that check reverts with `unexpectedly marked voted`. The whole `run()` is rolled
back: `split()` never executes, the gauge does not record 200e18, and the sink holds 0
dVOTE. An honest `carryVoteForward` still recasts the 100e18, and `split()` on that token
then reverts `Voted`.

**Provenance.** Pashov Audit Group finding C-01 recommends this assignment
([KittenSwap review, 2025-07-31](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-07-31.md)).
The report marks the finding Resolved and names fixes-review commit `e9a0af4` in
`Kittenswap/contracts-v2`. That repository is private, and the live Voter implementation
`0x957685ab613965edb7e4964e7698f192370e1284` is unverified, so the shipped source could
not be read. The patch applies the recommendation as written. Access-control and
already-voted checks from other findings in the same report are left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro.sol](patch/src/test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro.sol);
[test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro_patch.sol](test/61950-c-01-carryvoteforward-enables-double-voting-pashov-audit-gro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_carryVoteForward_doubleVoting` (control, original code) | PASS: gauge records 200e18 from 100e18 of voting power |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `unexpectedly marked voted`; sink holds 0 dVOTE, gauge votes rolled back to 0 |
| `test_patched_carryVoteForwardMarksVotedAndBlocksSplit` (functionality) | PASS: carry-forward recasts 100e18 and marks the token voted; `split()` reverts `Voted`; a fresh token can still `vote()`, gauge total 150e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Voter. "Go to the fix" stops on the `voted` write that
`carryVoteForward` now performs.
