# Unbatched `startPool` can be front-run — initial mint theft

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/logic/missing-check
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.md -->
<!-- date: 2021-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | An honest LP's preloaded base is minted to a front-runner |
| **Vulnerable contract** | `Strategy.startPool` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Strategy` via `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2021-06 |
| **Compiler** | `solc 0.8.24` (synthetic) |
| **Bug class** | Initial mint assigned to `msg.sender` |

## TL;DR

If liquidity is transferred to the Strategy before the router's batch reaches `startPool`, an attacker can front-run that call and receive the entire initial strategy-token mint.

## Background

Yield Protocol expects users to use a batchable router to transfer funds and start a pool atomically. The audited function instead uses the caller as the initial token recipient.

## The vulnerable code

```solidity
if (totalSupply == 0) strategyBalance[msg.sender] = baseBalance; // @> caller owns preloaded funds
```

## Root cause

The function derives ownership from `msg.sender` rather than an explicit beneficiary tied to the deposit or a router-authenticated intent.

## Preconditions

- A user has transferred underlying into the Strategy.
- `startPool` is callable in a separate, publicly visible transaction.

## Attack walkthrough

1. `seed(100)` models the honest user's transfer.
2. The attacker front-runs `startPool` and becomes the initial recipient.
3. The `Proof` event at [output.txt:376](output.txt) records 100 stolen strategy tokens.

## Diagrams

```mermaid
sequenceDiagram
    participant LP as Honest LP
    participant A as Front-runner
    participant S as Strategy
    LP->>S: transfer underlying
    A->>S: startPool()
    S-->>A: initial strategy-token mint
```

## Remediation

Mint to an explicit beneficiary supplied by the router, require an atomic transfer-and-start flow, or make the first pool initialization governance-controlled.

## Fix

**Start the strategy only through governance, minting to a named recipient.** The public
`startPool()` becomes the internal `_init(address to)`, which mints the initial strategy tokens to
an explicit recipient instead of `msg.sender`. This is the design Yield shipped in
[Strategy v2](https://github.com/yieldprotocol/strategy-v2/blob/master/src/Strategy.sol): the
first mint happens only through the governance-gated `init(address to)`, which calls the internal
`_init(to)`. The function body, the storage layout and `seed()` are unchanged.

```diff
-    function startPool() external {
+    function _init(address to) internal {
         require(totalSupply == 0 && baseBalance > 0, "already started");
-        // @> Initial strategy tokens go to whoever front-runs startPool().
-        strategyBalance[msg.sender] = baseBalance;
+        // FIX: internal, and the first mint goes to the recipient governance names, never to the caller.
+        strategyBalance[to] = baseBalance;
         totalSupply = baseBalance;
     }
```

The patched copy of the PoC's `Exploit` still sends the same `startPool()` calldata. It goes
through a one-function interface, because the patched contract no longer declares that function:

```diff
-        strategy.startPool(); // attacker front-runs the intended caller
+        IStrategyV1(address(strategy)).startPool(); // attacker front-runs the intended caller
```

**Why it stops the exploit.** The attack relies on anyone being able to call `startPool()` after
the LP has preloaded base, and on the first mint going to that caller. With the fix, the Strategy
has no external function for that selector and no fallback, so the front-run call reverts with
empty data and `run()` reverts with it. The attacker gets 0 strategy tokens (100 in the vulnerable
run), `totalSupply` stays 0 and the LP's 100 base stay in the Strategy until governance
initializes it to the recipient it names.

**Provenance.** Trail of Bits recommended not minting tokens to the callers of protocol functions
(TOB-YP2-009). Yield first made `startPool` `auth` (commit
[3512afa](https://github.com/yieldprotocol/strategy-v2/commit/3512afa4cc0aee9599f36e69ea4e6bd3210f928d),
2021-10-08), which still minted to `msg.sender`. The
[report's](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf) Fix Log
(2021-10-18) lists the finding as Not fixed. Strategy v2 then replaced it with
`init(address to) external auth` → `_init(to)`, which mints to `to`. The patch follows that design.
An `auth` or owner check alone would not block this PoC's model: the `Exploit` deploys the
Strategy, so it would become its governance. The governance-gated external `init` therefore lives
in the patch test, as a Strategy subclass deployed by governance.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.sol](patch/src/test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.sol);
[test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft_patch.sol](test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the front-runner receives all 100 initial strategy tokens (`Proof(100, 100)`) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts on the `startPool()` call; a direct front-run leaves the caller with 0 tokens, `totalSupply` 0 and the 100 base in the Strategy |
| `test_patched_governanceInitMintsToNamedRecipient` | PASS: a front-runner's `init` is rejected; governance's `init(lp)` mints 100 tokens to the LP and none to the caller; a second `init` reverts with `already started` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Strategy. "Go to the fix" stops on the `startPool()` call, which now
reverts.

## How to reproduce

```bash
cd evm-hack-registry/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.md)
- [Trail of Bits Yield V2 review](https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf)
- [Synthetic test](test/16983-failure-to-use-the-batched-transaction-flow-may-enable-theft.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/YieldV2.pdf*
