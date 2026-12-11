# SatsBridge: anyone can route a forwarder and take its tokens

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46080-permissionless-route-creation-leads-to-contract-dos-and-toke.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 service tokens move to the attacker. The admin sweep reverts |
| **Vulnerable contract** | `ForwarderHashedTimelockERC20.route` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · local · 2025-01 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Permissionless route with an unbounded timelock and a known preimage |

## TL;DR

`route()` can be called by anyone while the forwarder is in its initial state. An attacker points the route at themselves, uses a preimage they already know, and sets the timelock to `type(uint256).max`. The admin can no longer sweep. `settle` with the known preimage transfers the forwarder's 100 tokens to the attacker.

## Background

Cantina's January 2025 SatsBridge review, reported by Sujith Somraaj, on `ForwarderHashedTimelockERC20.route` at line 64. The report gives a permanent-DoS scenario and a theft scenario. This run does both: the admin transfer reverts, then `settle` pays the attacker. SatsBridge later required `msg.sender == owner()` for outgoing routes, in commit 05ea0763.

## The vulnerable code

```solidity
counterparty = _counterparty; // @> VULN: any caller can bind the forwarder's tokens
incoming = _incoming;
hashlock = _hashlock;
timelock = _timelock; // no upper bound
```

```diff
+ require(msg.sender == owner, "Only owner can set outgoing transfers");
+ require(_timelock <= block.timestamp + 2 days);
+ require(_hashlock != bytes32(0));
```

## Root cause

`route` changes the forwarder out of the initial state with no caller check and no bound on the lock. `transfer` refuses to run once that state has changed. `settle` pays whoever the route named, as long as the preimage matches a hash the attacker chose.

## Preconditions

- The forwarder holds 100 service tokens and `counterparty` is unset.
- The attacker calls `route` with `incoming = false`, so they do not have to deposit.
- The hashlock is `sha256` of a preimage the attacker knows.

## Attack walkthrough

1. The attacker calls `route` with themselves as counterparty, timelock `uint256` max, and a known hashlock.
2. The admin calls `transfer`. It reverts because the state is no longer initial.
3. The attacker calls `settle` with the preimage.
4. The forwarder transfers 100 tokens to the attacker and its balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Forwarder holds 100 service tokens"] --> B["Attacker calls route with a known preimage"]
    B --> C["VULN counterparty and max timelock are stored"]
    C --> D["Admin sweep reverts because state is no longer initial"]
    D --> E["settle matches the preimage"]
    E --> F["100 tokens move to the attacker"]
```

## Impact

The project cannot recover the 100 tokens through the admin `transfer`. The attacker receives all 100. A forwarder that nobody has routed can still be swept by the admin, which the control test shows.

## Remediation

Require the owner for an outgoing route, cap the timelock, reject a zero hashlock, and sweep leftover service tokens to a treasury when a route is reset.

## Fix

**Let only the forwarder's owner open a route.** `route()` now requires `msg.sender == owner`
before it writes any route field. Nothing else changes: the storage layout, the interface,
`transfer` and `settle` are untouched. This is the permission check SatsBridge shipped in commit
05ea0763, as recorded in the fix log of the [Cantina report](https://cdn.cantina.xyz/reports/cantina_satsbridge_january2025.pdf).

```diff
     function route(address _counterparty, bool _incoming, bytes32 _hashlock, uint256 _timelock, address _token, uint256 _amount) external {
         require(state == State.Init, "init");
-        counterparty = _counterparty; // @> VULN: any caller can bind the forwarder's tokens
-        // FIX: require(msg.sender == owner) for outgoing routes, and require(_timelock <= block.timestamp + 2 days)
+        require(msg.sender == owner, "Only owner can set outgoing transfers"); // FIX: only the owner may route the forwarder's tokens
+        counterparty = _counterparty; // reached by the owner only
         incoming = _incoming;
         hashlock = _hashlock;
         timelock = _timelock; // STORY3 no upper bound
```

**Why it stops the exploit.** Both the blocked sweep and the theft start with the attacker
moving the forwarder out of its initial state through `route()`. The forwarder's owner is the
`Admin` contract, so the `Exploit`'s call now reverts with `Only owner can set outgoing transfers`
before any field is written. The revert unwinds the whole `run()`: the forwarder stays in its
initial state with 100 BOB, no counterparty and no timelock, the attacker gets 0, and the admin
sweep of the 100 BOB still succeeds afterwards.

**Provenance.** Cantina recommended access control on `route()` plus input checks (a timelock
cap such as `block.timestamp + 2 days`, a non-zero hashlock, token and amount checks). SatsBridge
fixed the finding in commit 05ea0763, and the report's fix log records only the owner check for
outgoing routes, with this exact message. The timelock cap and hashlock check that the
Remediation section and the diff under "The vulnerable code" list were recommendations; the patch
leaves them out because the report does not say they shipped. The real contract
applies the check only to outgoing routes, because an incoming route pulls a deposit from the
counterparty. This reduction has no incoming deposit and `settle()` always pays the counterparty
from the forwarder's own balance, so every route here is an outgoing payment in effect and the
check applies to every route; applied only when `_incoming == false`, a route with
`incoming = true` would still open the same theft. The SatsBridge repository is not public, so the
commit itself could not be read.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke.sol](patch/src/test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke.sol);
[test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke_patch.sol](test/46080-permissionless-route-creation-leads-to-contract-dos-and-toke_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/46080-permissionless-route-creation-leads-to-contract-dos-and-toke_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_steals_100_and_blocks_admin` (control, original code) | PASS: admin sweep blocked, attacker holds 100 BOB, forwarder 0, timelock `uint256` max |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Only owner can set outgoing transfers`; forwarder keeps 100 BOB in its initial state, attacker 0, then the admin sweeps the 100 |
| `test_patched_nonOwnerCannotRouteEitherDirection` | PASS: a non-owner's route reverts with `incoming` false and true; the forwarder keeps 100 |
| `test_patched_ownerRouteAndSettleStillWork` (functionality) | PASS: the owner routes 40 BOB to a payee, a wrong preimage reverts `hash`, any caller with the preimage settles, the payee gets 40 and the forwarder keeps 60 |
| `test_patched_adminSweepStillWorks` (functionality) | PASS: the admin sweeps 100 BOB from an unrouted forwarder |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed forwarder. "Go to the fix" stops on the owner check in `route()`
that now reverts.

## How to reproduce

```bash
cd 46080-permissionless-route-creation-leads-to-contract-dos-and-toke_exp
forge test -vv
```

`test_exploit_attacker_steals_100_and_blocks_admin` asserts the admin is blocked and the attacker holds 100 ether of the token. `test_control_owner_only_route_keeps_admin_sweep` asserts an unrouted forwarder can still be swept. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46080-permissionless-route-creation-leads-to-contract-dos-and-toke.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_satsbridge_january2025.pdf
