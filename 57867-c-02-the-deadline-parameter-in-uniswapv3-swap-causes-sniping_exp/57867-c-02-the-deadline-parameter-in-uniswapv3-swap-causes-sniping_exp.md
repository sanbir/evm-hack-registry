# DaosLive — the snipe swap is sent with deadline 0

> **Vulnerability classes:** vuln/logic/missing-check · vuln/input-validation/missing · vuln/dos/griefing

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping_exp.sol](test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.md -->
<!-- date: 2025-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the snipe of **1000** ether of tokens reverts, and **0** tokens move |
| **Protocol** | DaosLive `finalize` / Uniswap V3 `exactInputSingle` |
| **Vulnerable code** | `ExactInputSingleParams` is built without `deadline`, so the field is **0** |
| **Bug class** | A missing deadline is already expired |
| **Finding** | Shieldify — DaosLive · C-02 · id 57867 |
| **Report** | [DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.md) |
| **Status** | Reproduced against `checkDeadline` from Uniswap v3-periphery |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`finalize` builds `ExactInputSingleParams` without a deadline. The field defaults to **0**. The router enforces `block.timestamp <= deadline`. **0** is before this block's timestamp, so the snipe reverts and DaosLive receives **0** of the **1000** ether of tokens it tried to buy.

A stored deadline of **0** is the same past instant: `finalizeAtStored` reverts with `Transaction too old`. Passing `deadline: block.timestamp` lets the swap mint the **1000** ether of tokens.

## The vulnerable code

```solidity
// @> VULN: deadline is omitted on the audited struct, so it is 0 and already expired.
uint256 deadline = passNow ? block.timestamp : 0;
```

The router check, from `PeripheryValidation.checkDeadline`:

```solidity
require(block.timestamp <= params.deadline, "Transaction too old");
```

The audited call site is `DaosLive.sol` line 314 at commit `9a1856db`. The struct literal in the report has no `deadline` field.

## Root cause

Uniswap treats a deadline of **0** as already expired. Omitting the field does not mean "no deadline". It means "deadline in the past", and `finalize` cannot snipe.

## Preconditions

- `block.timestamp` is greater than **0**. It is, on this block, with no warp inside `run`.
- The snipe amount is **1000** ether. The router would mint that many tokens if the deadline check passed.

## Attack walkthrough

1. Store deadline **0** and require `block.timestamp > storedDeadline`.
2. Call `finalize`. It passes deadline **0** into `exactInputSingle`.
3. The router require fails. The low-level call returns false.
4. DaosLive's token balance is **0**.

Control: `passNow` is true, so `finalize` passes `block.timestamp` and the router mints **1000** ether of tokens to DaosLive. A second call that passes the stored deadline of **0** reverts with `Transaction too old`.

## Diagrams

```mermaid
flowchart TD
  A["finalize builds the swap params"] --> B["deadline is left at 0"]
  B --> C["The router requires the block timestamp to be at or before the deadline"]
  C --> D["0 is already in the past so the require reverts"]
  D --> E["0 of the 1000 tokens are minted"]
```

## Impact

Every snipe from `finalize` reverts. **0** of the **1000** ether of tokens move. The launch path that depends on this swap does not complete. Setting the deadline to `block.timestamp` moves the **1000** tokens, and a stored deadline that is already past is still rejected.

## Remediation

Set `deadline` on `ExactInputSingleParams` to a timestamp at or after `block.timestamp`. Do not leave the field at its zero default.

## Fix

**Pass block.timestamp as the snipe swap's deadline.** In `finalize`, the deadline sent in
`ExactInputSingleParams` is `block.timestamp` instead of the zero default. That is the only code
change: the storage layout (`passNow` stays, now unused), the interface, `finalizeAtStored` and
the router's `checkDeadline` are as before.

```diff
     function finalize() external returns (uint256 amountOut) {
-        // @> VULN: deadline is omitted on the audited struct, so it is 0 and already expired.
-        uint256 deadline = passNow ? block.timestamp : 0;
+        // FIX: deadline is set explicitly to the current block, so the router's check passes.
+        uint256 deadline = block.timestamp;
         amountOut = router.exactInputSingle(
             ExactInputSingleParams({
                 tokenIn: address(0),
```

**Why it stops the exploit.** The harm is the denial of service: the router requires
`block.timestamp <= deadline` and a deadline of **0** always fails, so `finalize` reverts and
DaosLive receives **0** of the **1000** ether of tokens. With the fix the check holds with
equality, `finalize` completes and mints **1000** ether of tokens to DaosLive. The run's own check
that the snipe reverted (`require(snipeReverted, "snipe reverts")`) now fails, so `run()` reverts
with `snipe reverts`. Afterwards, with the same stored deadline of **0**, `finalize` returns
1000e18 and DaosLive holds 1000e18 tokens.

**Provenance.** Shieldify's recommendation for C-02: set `deadline` explicitly, e.g. to
`block.timestamp`. The report lists C-02 as Fixed, reviewed at commit `f65c39d` of
`ED3N-Ventures/daoslive-sc`, but that repository is not public (GitHub returns 404 for it and
for both review commits), so the shipped code could not be checked; the patch applies the
recommendation. In this PoC the omitted struct field is modelled by the local
`passNow ? block.timestamp : 0` with `passNow` false; the patch makes that local always
`block.timestamp`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.sol](patch/src/test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.sol);
[test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping_patch.sol](test/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_zero_deadline_moves_zero_tokens` (control, original code) | PASS: the snipe reverts, 0 tokens move |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `snipe reverts`; then `finalize` with the stored deadline still 0 returns 1000e18 and DaosLive holds 1000e18 |
| `test_patched_finalizeSnipesAndRouterStillChecksDeadline` (functionality) | PASS: `finalize` moves 1000e18 at two block times 30 days apart; the router still rejects a deadline one second in the past with `Transaction too old` and accepts one equal to `block.timestamp` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed DaosLive. "Go to the fix" stops on the line that sets the deadline to
the current block.

## Sources

- [AuditVault finding 57867](https://github.com/Auditware/AuditVault/blob/main/findings/57867-c-02-the-deadline-parameter-in-uniswapv3-swap-causes-sniping.md)
- [Shieldify DaosLive review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
- [ED3N-Ventures/daoslive-sc@9a1856db DaosLive.sol](https://github.com/ED3N-Ventures/daoslive-sc/blob/9a1856db2060b609a17b24aa72ab35f2cdf09031/contracts/DaosLive.sol)
- [Uniswap v3-periphery PeripheryValidation](https://github.com/Uniswap/v3-periphery/blob/v1.0.0/contracts/base/PeripheryValidation.sol)

### Taxonomy

- `severity/high`
- `vuln/logic/missing-check` · `vuln/input-validation/missing` · `vuln/dos/griefing`
