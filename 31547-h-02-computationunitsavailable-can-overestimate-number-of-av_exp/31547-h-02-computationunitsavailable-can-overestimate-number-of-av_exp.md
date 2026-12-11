# Subsquid: computationUnitsAvailable over-reports for short stakes

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md -->

## Root cause

GatewayRegistry.computationUnitsAvailable computes a peer's per-epoch compute units as `computationUnits * epochLength / (lockEnd - lockStart)`, where `computationUnits` is the TOTAL units granted for the whole staking window and `(lockEnd - lockStart)` is that window's duration. There is no minimum staking duration, so when duration < epochLength the ratio epochLength/duration is > 1 and the reported per-epoch figure exceeds the total the peer ever paid for. Staking 10 SQD for a 1-block window against epochLength=5 grants 10 total units but computationUnitsAvailable reports 50 -- a 5x (factor = epochLength) free inflation of the compute-unit allocation. computationUnitsAvailable is consumed off-chain to allocate work to peers, so a malicious peer repeatedly staking tiny short-duration amounts inflates its allocation at no cost. Reproduces the report's exact logged output (Stake compute units: 10 / Available compute units: 50). Silent accounting/over-allocation harm with no positive transfer to the attacker -> the 40-unit free over-allocation (available - granted) is minted to SINK 0x..D00d on the CU marker token.

```solidity
        for (uint256 i = 0; i < _stakes.length; i++) {
            Stake memory _stake = _stakes[i];
            if (
                _stake.lockStart <= blockNumber && _stake.lockEnd > blockNumber
            ) {
                total +=
                    (_stake.computationUnits * epochLength) / // @> VULN (this line)
```

## Why it's exploitable here

GatewayRegistry.computationUnitsAvailable computes a peer's per-epoch compute units as `computationUnits * epochLength / (lockEnd - lockStart)`, where `computationUnits` is the TOTAL units granted for the whole staking window and `(lockEnd - lockStart)` is that window's duration. There is no minimum staking duration, so when duration < epochLength the ratio epochLength/duration is > 1 and the reported per-epoch figure exceeds the total the peer ever paid for. Staking 10 SQD for a 1-block window against epochLength=5 grants 10 total units but computationUnitsAvailable reports 50 -- a 5x (factor = epochLength) free inflation of the compute-unit allocation. computationUnitsAvailable is consumed off-chain to allocate work to peers, so a malicious peer repeatedly staking tiny short-duration amounts inflates its allocation at no cost. Reproduces the report's exact logged output (Stake compute units: 10 / Available compute units: 50). Silent accounting/over-allocation harm with no positive transfer to the attacker -> the 40-unit free over-allocation (available - granted) is minted to SINK 0x..D00d on the CU marker token.

## Attack path

```mermaid
flowchart TD
  S0["Setup: compute-unit accounting"]
  S1["Peer stakes for a short window"]
  S2["Per-epoch availability computed"]
  S3["Units scaled by epoch length"]
  S4["Ratio exceeds one for short stakes"]
  H["GatewayRegistry.computationUnitsAvailable computes a peer's "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L106** — Setup: compute-unit accounting: Setup: the registry tracks each peer's staked SQD and the compute units it was granted.
2. **L136** — Peer stakes for a short window: A peer stakes 10 SQD granting 10 total compute units over a 1-block lock window.
3. **L147** — Per-epoch availability computed: computationUnitsAvailable derives how many units the peer may use in the current epoch.
4. **L154** — Units scaled by epoch length: The available figure scales the granted units by epochLength over the stake's duration.
5. **L156** — Ratio exceeds one for short stakes: Root cause: per-epoch units = total * epochLength / duration; with no minimum duration, duration < epochLength makes the ratio > 1.
6. **L159** — 10 granted units report as 50: A 1-block stake against epochLength=5 reports 50 available units — 5x the 10 the peer paid for.
7. **L166** — Free compute-unit inflation: computationUnitsAvailable feeds off-chain work allocation, so a peer repeatedly staking tiny short amounts inflates its allocation at no cost.
8. **L175** — Over-allocation marked at sink: The 40-unit free over-allocation (available minus granted) is recorded at the harm-probe sink.

## Fix

**Cap a stake that lasts at most one epoch at the units it was granted.** In
`computationUnitsAvailable`, a stake whose window (`lockEnd - lockStart`) is no longer than
`epochLength` now adds its total `computationUnits`; stakes spanning more than one epoch keep
the per-epoch share `computationUnits * epochLength / duration`. The three vulnerable lines are
replaced in place; storage layout, `stake()` and the external interface are unchanged.

```diff
             if (
                 _stake.lockStart <= blockNumber && _stake.lockEnd > blockNumber
             ) {
-                total +=
-                    (_stake.computationUnits * epochLength) / // @> VULN: per-epoch units = total * epochLength / duration; when duration < epochLength this exceeds the total ever granted, inflating the allocation at no cost
-                    (uint256(_stake.lockEnd - _stake.lockStart));
+                total += (_stake.lockEnd - _stake.lockStart) <= epochLength
+                    ? _stake.computationUnits // FIX: a stake lasting at most one epoch can use at most the units it was granted
+                    : (_stake.computationUnits * epochLength) / (uint256(_stake.lockEnd - _stake.lockStart));
             }
```

**Why it stops the exploit.** The attack relies on a 1-block stake being scaled up by
`epochLength / duration = 5`. With the cap, the 10 SQD stake for 1 block reports the 10 units it
was granted instead of 50, so no free over-allocation exists. The PoC's `Exploit.run()` asserts
the inflated figure, so on the patched code it reverts with `available mismatch` and nothing is
recorded at the sink. Stakes of one epoch or longer report exactly what they did before.

**Provenance.** Pashov's recommendation was a minimum staking duration of one epoch. Subsquid
instead capped the view in [commit b4e0dab](https://github.com/subsquid/subsquid-network-contracts/commit/b4e0dabcbae01dfd7625983566622a9df676c01b)
("Limit CUs per epoch by total amount"): `if (_stake.duration <= epochLength) return _stake.computationUnits;`.
Inside the multi-stake loop that early `return` would drop every other active stake of the
peer, so the patch adds the short stake's units to `total` instead: same cap, correct sum. This
PoC's `Stake` has no `duration` field, so the patch uses `lockEnd - lockStart`, as the
vulnerable line does. (Subsquid later moved to one stake per operator, and the current
`computationUnitsAvailable` keeps the same `duration <= epochLength` cap.)

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av.sol](patch/src/test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av.sol);
[test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av_patch.sol](test/31547-h-02-computationunitsavailable-can-overestimate-number-of-av_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_shortDurationInflatesComputeUnits` (control, original code) | PASS: 10 units granted, 50 reported available, 40 over-allocated to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `available mismatch`; nothing minted to the sink; the same 1-block stake reports 10 available for 10 granted |
| `test_patched_perEpochShareStillWorks` (functionality) | PASS: 20-block stake of 2000 units still reports 500 per epoch, a one-epoch stake its full 50, stakes add up (510), expired stakes count 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed registry. "Go to the fix" stops on the capped line in
`computationUnitsAvailable`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 31547-h-02-computationunitsavailable-can-overestimate-number-of-av_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
