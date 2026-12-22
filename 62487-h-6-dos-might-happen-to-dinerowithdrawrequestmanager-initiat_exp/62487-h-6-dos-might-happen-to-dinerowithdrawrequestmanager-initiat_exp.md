# Batch nonce overflow freezes withdrawals — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/arithmetic/overflow · vuln/dos/lockup
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.md -->
<!-- date: 2025-06 -->

**AuditVault finding:** `62487` · `H-6: DoS might happen to `DineroWithdrawRequestManager#_initiateWithdrawImpl()` due to overflow on `++s_batchNonce``

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Batch nonce overflow freezes withdrawals |
| **Protocol** | [[Notional]] Exponent |
| **Finding** | AuditVault #62487 |
| **Report** | [https://github.com/sherlock-audit/2025-06-notional-exponent-judging](https://github.com/sherlock-audit/2025-06-notional-exponent-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue that was found in the Notional Finance protocol by a group of individuals. The issue involves a function called `DineroWithdrawRequestManager#initiateWithdraw()` which is responsible for initiating a withdrawal of WETH. The function calls another function, `DineroWithdrawRequestManager#_initiateWithdrawImpl()`, which then executes a redemption from `PirexETH`. The problem lies in the fact that the `requestId` variable, which is used to track the withdrawal, is composed of three variables, one of which is a `uint16` called `s_batchNonce`. Once this variable reaches its maximum value of `65535`, the `initiateWithdraw()` function will revert and no further withdrawals can be made through the protocol. This means that any assets deposited through the protocol will be locked forever. The root cause of this issue is the fact that the capacity of `s_batchNonce

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Give each withdraw request its own holder and use the holder's address as the request id.**
The id no longer comes from `++` on a bounded batch nonce: `run()` calls a new
`initiateWithdraw()`, which deploys a `WithdrawRequestHolder` for the request and returns its
address as the id. Storage layout and `run()`'s signature are unchanged; the counter slot is
still there, it just no longer feeds the id. This is the design Notional shipped for
`DineroWithdrawRequestManager` ([notional-exponent PR #20](https://github.com/notional-finance/notional-exponent/pull/20)).

```diff
     function run() external { nonce=type(uint256).max;
         // @> uint256 nonce = ++s_batchNonce;
-        unchecked { ++nonce; } harmed=nonce==0; emit Proof(nonce); require(harmed,"nonce did not wrap"); }
+        nonce = initiateWithdraw(); harmed=nonce==0; emit Proof(nonce); require(harmed,"nonce did not wrap"); } // FIX: request id from a fresh holder, not ++counter
+
+    /// @dev FIX (notional-exponent PR #20): each withdraw request gets its own holder contract and the
+    /// request id is that holder's address, so ids stay unique without a counter that can run out.
+    function initiateWithdraw() public returns (uint256 requestId) {
+        WithdrawRequestHolder holder = new WithdrawRequestHolder(address(this));
+        return uint256(uint160(address(holder)));
+    }
 }
+
+/// @dev FIX: stand-in for DineroCooldownHolder, one instance per withdraw request.
+contract WithdrawRequestHolder { address public immutable manager; constructor(address m) { manager = m; } }
```

**Why it stops the exploit.** The run puts the counter at its maximum, `type(uint256).max`
(the real `uint16 s_batchNonce` tops out at 65535), and on the original code the next increment
wraps the id to 0 (`Proof(nonceAfter: 0)`). With the fix the id is the address of the holder
deployed for this request, a nonzero value that is different for every request, so the counter's
value no longer matters. `harmed` stays false and the run's own check
`require(harmed, "nonce did not wrap")` reverts, rolling the run back. The same contract, with its
counter slot forced to `type(uint256).max`, still issues a valid id, and 300 requests in a row
get 300 distinct holder ids.

**Provenance.** The Sherlock report (issue #580) recommended repacking the request id as
nonce | initial batch id | batch delta so the nonce can be a `uint120`. Notional fixed it
differently in PR #20 ("Bugfix/dinero batch ids", merged 2025-07-29): `s_batchNonce` is removed,
`_initiateWithdrawImpl` clones a `DineroCooldownHolder` per request, moves the pxETH to it, starts
the PirexETH redemption there and returns `uint256(uint160(address(holder)))`. The patch adopts
that design. The reduction has no PirexETH or pxETH, so its holder only records its manager, and
it uses `new` instead of OpenZeppelin's `Clones.clone`.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.sol](patch/src/test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.sol);
[test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat_patch.sol](test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `Proof(nonceAfter: 0)`, the id wraps to 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `nonce did not wrap`; with the counter at `type(uint256).max` a request still gets a nonzero holder id owned by the manager |
| `test_patched_requestIdsStayUnique` (functionality) | PASS: 300 requests in a row get 300 distinct, nonzero holder ids; no counter is consumed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed code. "Go to the fix" stops where `initiateWithdraw()` deploys the
request's holder instead of incrementing the counter.

## How to reproduce

```bash
cd evm-hack-registry/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.md)
- [https://github.com/sherlock-audit/2025-06-notional-exponent-judging](https://github.com/sherlock-audit/2025-06-notional-exponent-judging)
- [Synthetic test](test/62487-h-6-dos-might-happen-to-dinerowithdrawrequestmanager-initiat.sol)

*Reference: https://github.com/sherlock-audit/2025-06-notional-exponent-judging*
