# KittenSwap — anyone can pin a CL gauge and collect the pool's fees

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check · vuln/logic/reward-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp.sol](test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — an attacker pins the pool's only gauge and receives **5,000 FEE** that had accrued on the pool |
| **Protocol** | KittenSwap concentrated-liquidity gauges |
| **Vulnerable code** | `CLGaugeFactory.createGauge` — no `msg.sender == voter` before `setGaugeAndPositionManager` |
| **Bug class** | Missing access control on a one-shot gauge registration |
| **Finding** | Pashov Audit Group — KittenSwap security review, 7 May 2025 · H-06 · id 58017 |
| **Report** | [KittenSwap-security-review_2025-05-07.md](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.md) |
| **Status** | Audit finding. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

1. A CL pool holds **5,000 FEE** of accrued swap fees and its `gauge` slot is still empty.
2. `createGauge` does not check that the caller is the voter. The attacker calls it and supplies their own address as the internal bribe.
3. The pool's `setGaugeAndPositionManager` accepts the first gauge and never another. The factory marks `isGauge`.
4. The real `Voter.createCLGauge` reverts, because the slot is taken.
5. `claimFees` on the attacker gauge forwards the **5,000 FEE** to the attacker.

## The vulnerable code

The factory deploys a gauge and immediately pins it on the pool. The audit's fix is a voter check that this function does not have.

```solidity
function createGauge(
    address _pool,
    address _internal_bribe,
    address _kitten,
    bool _isPool
) external returns (address) {
    CLGauge newGauge = new CLGauge();
    newGauge.initialize(_pool, _internal_bribe, _kitten, voter, voter, nfp, _isPool);
    CLPool(_pool).setGaugeAndPositionManager(address(newGauge), nfp); // @> VULN: anyone pins the pool's one-shot gauge
    // FIX: require(msg.sender == voter, "Only voter can create gauge");
    isGauge[address(newGauge)] = true;
    return address(newGauge);
}
```

The pool side, quoted by the finding, rejects every caller after the first:

```solidity
function setGaugeAndPositionManager(address _gauge, address _nft) external {
    require(msg.sender == factory, "only gauge factory");
    require(gauge == address(0), "gauge set"); // @audit Can only be called once
    gauge = _gauge;
    nft = _nft;
}
```

Official gauges forward the pool's accrued fees to the `internal_bribe` stored at initialization. The attacker chooses that address.

## Root cause

Gauge creation is a one-shot registration on the pool, but the factory function that performs it is permissionless. The voter is not the only caller who can consume the slot, and the bribe address is caller-supplied, so the gauge that wins the slot also decides where fees go.

## Preconditions

- The pool's `gauge` is still `address(0)`.
- The pool holds a non-zero fee balance.
- The attacker can call `CLGaugeFactory.createGauge` directly.

## Attack walkthrough

1. The pool is funded with **5,000 FEE** and has no gauge.
2. The attacker calls `createGauge(pool, attacker, kitten, true)`.
3. The factory deploys a `CLGauge`, initializes it with the attacker as `internalBribe`, and calls `setGaugeAndPositionManager`. `isGauge[gauge]` becomes true.
4. `Voter.createCLGauge` hits `require(gauge == address(0))` and reverts.
5. `claimFees` calls `pool.collectTo(internalBribe)`. The pool transfers **5,000 FEE** to the attacker.
6. Attacker balance is **5,000 FEE**. Pool balance is 0. `pool.gauge()` is the attacker gauge.

Control: `CLGaugeFactoryFixed` reverts the attacker's `createGauge` with `Only voter can create gauge`. The slot stays empty and the 5,000 FEE stays on the pool. The voter then creates the gauge and the same 5,000 FEE is paid to the protocol bribe, not the attacker.

## Diagrams

```mermaid
flowchart TD
  A["Pool holds 5000 FEE and gauge is empty"] --> B["Attacker calls createGauge"]
  B --> C["No voter check on the factory"]
  C --> D["setGaugeAndPositionManager pins the gauge"]
  D --> E["Voter createCLGauge reverts"]
  E --> F["claimFees sends 5000 FEE to the attacker"]
```

## Impact

The attacker-created gauge is the pool's real gauge: the factory lists it, the pool stores it, and fee collection pays it. In this run that payment is exactly **5,000 FEE**. The legitimate voter can no longer install a gauge on the same pool.

## Remediation

Require `msg.sender == voter` at the start of `createGauge`, before the gauge is deployed and before `setGaugeAndPositionManager`.

## Fix

**Let only the voter create CL gauges.** `CLGaugeFactory.createGauge` now begins with
`require(msg.sender == voter, "Only voter can create gauge")`, the check the Pashov review
recommends for H-06. Nothing else in the function changes, and the storage layout and the
external interface are the same. The patched copy also drops the `FIX:` comment that described
this check and rewords the `@> VULN` marker, so the lines from the gauge deployment on keep their
numbers.

```diff
     /// @dev Finding body, reduced only by replacing ERC1967Proxy with `new CLGauge`.
-    ///      FIX: require(msg.sender == voter, "Only voter can create gauge");
     function createGauge(address _pool, address _internal_bribe, address _kitten, bool _isPool)
         external
         returns (address)
     {
+        require(msg.sender == voter, "Only voter can create gauge"); // FIX: only the voter may create gauges
         CLGauge newGauge = new CLGauge();
         newGauge.initialize(_pool, _internal_bribe, _kitten, voter, voter, nfp, _isPool);
-        CLPool(_pool).setGaugeAndPositionManager(address(newGauge), nfp); // @> VULN: anyone pins the pool's one-shot gauge
+        CLPool(_pool).setGaugeAndPositionManager(address(newGauge), nfp); // only the voter reaches this one-shot pin
         gaugeFor[_pool] = address(newGauge);
         isGauge[address(newGauge)] = true;
         return address(newGauge);
```

**Why it stops the exploit.** The attack depends on an outside caller reaching
`setGaugeAndPositionManager` first and choosing the internal bribe. With the fix, the
attacker's `createGauge` call reverts with `Only voter can create gauge` before a gauge is
deployed. `run()` reverts with it: the pool's gauge slot stays empty and the 5,000 FEE stay on the
pool. The voter can still create the gauge, and the same 5,000 FEE then go to the protocol bribe.

**Provenance.** The check is the report's recommendation, adopted verbatim. The report names a
fixes-review commit in `Kittenswap/contracts`, but that repository is not public and the report
gives no per-finding fix status, so the code KittenSwap shipped could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol](patch/src/test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.sol);
[test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_patch.sol](test/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_gauge_receives_fees` (control, original code) | PASS: the attacker gauge is pinned, the voter create reverts, the attacker receives 5,000 FEE |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Only voter can create gauge`; the pool keeps 5,000 FEE, the attacker gets 0, `pool.gauge()` is still empty |
| `test_patched_nonVoterCannotPinGauge` | PASS: a direct `createGauge` call from an EOA reverts; the slot stays empty |
| `test_patched_voterCreatesGaugeAndFeesGoToProtocolBribe` | PASS: `Voter.createCLGauge` pins and lists the gauge; `claimFees` pays 5,000 FEE to the protocol bribe; a second create reverts with `gauge set` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the voter check in
`createGauge`, which now reverts.

## Sources

- [AuditVault finding 58017](https://github.com/Auditware/AuditVault/blob/main/findings/58017-h-06-lack-of-access-control-in-clgauge-creation-allows-unaut.md)
- [Pashov KittenSwap review, 7 May 2025](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md)

### Taxonomy

- `severity/high` · `sector/governance` · `sector/nft`
- `vuln/access-control/missing-auth` · `vuln/logic/missing-check` · `vuln/logic/reward-calculation`
