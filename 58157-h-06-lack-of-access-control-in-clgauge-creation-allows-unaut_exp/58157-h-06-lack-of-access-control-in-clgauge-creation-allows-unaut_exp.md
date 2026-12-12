# KittenSwap: CLGauge creation lacks access control

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md -->

## Root cause

Permissionless CLGaugeFactory.createGauge lets an attacker front-run Voter.createCLGauge and consume the pool's one-shot setGaugeAndPositionManager slot, permanently reverting legitimate gauge creation (DoS of pool emissions/rewards) and binding the pool to an unauthorized gauge

```solidity
        address _pool,
        address _internal_bribe,
        address _kitten,
        bool _isPool
    ) external returns (address) { // @> VULN (this line)
```

## Why it's exploitable here

Permissionless CLGaugeFactory.createGauge lets an attacker front-run Voter.createCLGauge and consume the pool's one-shot setGaugeAndPositionManager slot, permanently reverting legitimate gauge creation (DoS of pool emissions/rewards) and binding the pool to an unauthorized gauge

## Attack path

```mermaid
flowchart TD
  S0["createGauge has no caller check"]
  S1["Gauge proxy initialized"]
  S2["Pool's one-shot gauge slot consumed"]
  S3["Setup: Voter wired to factory"]
  S4["Setup: Voter base token stored"]
  H["Permissionless CLGaugeFactory.createGauge lets an attacker f"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L190** — createGauge has no caller check: Root cause: CLGaugeFactory.createGauge is external with no require(msg.sender == voter), so anyone can deploy a gauge for any pool.
2. **L194** — Gauge proxy initialized: The new gauge is deployed as an EIP-1967 proxy and its initializer is encoded here, wiring it to the attacker-chosen pool.
3. **L210** — Pool's one-shot gauge slot consumed: createGauge calls the pool's setGaugeAndPositionManager, which reverts if a gauge is already set — a single irreversible binding per pool.
4. **L223** — Setup: Voter wired to factory: Setup: the legitimate Voter stores the gauge factory it will call during official gauge creation.
5. **L224** — Setup: Voter base token stored: Setup: the Voter records the base reward token used for emissions to gauges.
6. **L227** — Legit createCLGauge now reverts: When the Voter finally calls createCLGauge the pool slot is already taken by the attacker's gauge, so official creation reverts — an emissions DoS.

## Fix

**Let only the Voter create CL gauges.** `CLGaugeFactory.createGauge` gets one new first
statement, `require(msg.sender == voter, "Only voter can create gauge")`, the check Pashov Audit
Group recommended for H-06. Nothing else changes: same storage, same external interface, and the
pool's one-shot `setGaugeAndPositionManager` stays as it is.

```diff
     function createGauge(
         address _pool,
         address _internal_bribe,
         address _kitten,
         bool _isPool
-    ) external returns (address) { // @> VULN: no `require(msg.sender == voter)` — anyone can create a gauge and front-run Voter.createCLGauge
+    ) external returns (address) {
+        require(msg.sender == voter, "Only voter can create gauge"); // FIX: only the Voter may create a gauge and bind it to a pool
         CLGauge newGauge = CLGauge(
             address(
                 new ERC1967Proxy(
```

**Why it stops the exploit.** The attack is a direct call to `factory.createGauge(pool, …)` made
before the Voter's `createCLGauge`, so that the attacker's gauge takes the pool's only gauge slot.
With the fix that call comes from the attacker's contract, not the Voter, and reverts with
"Only voter can create gauge" before any gauge proxy is deployed or the pool is touched. `run()`
reverts with it: the pool's gauge and position manager stay unset, no DoS is recorded (0
DOSGAUGE at the harm probe instead of 1), and the Voter can still create the official gauge for
that pool afterwards.

**Provenance.** The fix is the report's recommendation, adopted verbatim including the revert
message ([Pashov Audit Group, KittenSwap review, H-06](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md)).
The report lists a fixes-review commit (`bb528db` in `Kittenswap/contracts`), but that repository
is not public, so the change KittenSwap shipped could not be inspected. Velodrome Slipstream, whose
CL pools have the same one-shot `setGaugeAndPositionManager`, has the same caller check in its
`CLGaugeFactory.createGauge` (`require(msg.sender == voter, "NV")`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol](patch/src/test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol);
[test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_patch.sol](test/58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_permissionlessCreateGauge_DoSsLegitGauge` (control, original code) | PASS: the pool is bound to the attacker's gauge, the Voter's `createCLGauge` reverts, 1 DOSGAUGE (1e18) marked at the harm probe |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with "Only voter can create gauge"; pool gauge and nft still unset, 0 marked at the harm probe; the Voter then creates the official gauge |
| `test_patched_onlyVoterCanCreateGauge` (caller check) | PASS: a direct `createGauge` from any other address reverts and leaves the pool unbound |
| `test_patched_voterCreatesGauge` (functionality) | PASS: the Voter's gauge is deployed, initialised with the Voter's parameters and bound to the pool; the pool's slot is still one-shot |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the new caller check in
`createGauge`, where the attacker's call reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58157-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
