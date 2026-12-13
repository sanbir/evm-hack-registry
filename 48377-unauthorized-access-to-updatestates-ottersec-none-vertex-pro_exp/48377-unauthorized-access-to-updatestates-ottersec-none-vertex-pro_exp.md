# Vertex — updateStates accepts any dt

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro.md -->
<!-- date: 2023-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Vertex |
| **Finding** | OtterSec, March 2023, AuditVault 48377 |
| **Vulnerable code** | `updateStates` has no `onlyEndpoint` |
| **Harm** | A one-year dt doubles the index. The caller withdraws 2000 USDC and leaves the other 1000 unbacked. Endpoint dt 0 pays 1000. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

Spot `updateStates` is supposed to be called by the endpoint, which tracks `lastUpdated` and passes the real `dt`. The function is public. Any caller can pass any `dt`, and interest is linear in that `dt`.

Two deposits of 1000 USDC sit at index 1. A same-block endpoint call would pass `dt = 0`. `updateStates(365 days)` at a 100% annual rate sets the index to 2. The caller's 1000 shares withdraw 2000, which is the entire cash. The other depositor's shares are still 1000 and the cash is 0.

The endpoint path with `dt = 0` pays 1000 and leaves the other 1000 in the engine.

## The vulnerable code

```solidity
function updateStates(uint256 dt) external {
    // @> VULN: any caller can pass dt. onlyEndpoint is missing.
    index += index * dt / YEAR;
}
```

The fixed entrypoint:

```solidity
function updateStatesAsEndpoint(uint256 dt) external {
    require(msg.sender == endpoint, "onlyEndpoint");
    index += index * dt / YEAR;
}
```

## Root cause

`dt` is an argument instead of a difference the endpoint computed from stored timestamps. Without `onlyEndpoint`, the argument is an interest multiplier the caller chooses.

## Preconditions

The engine holds two 1000 USDC deposits at index 1. The rate in this reduction is 100% per year, so one supplied year doubles balances. The honest elapsed time in this single block is 0. No warp.

## Attack walkthrough

1. Index is 1. Cash is 2000 USDC. Caller shares are 1000.
2. Call `updateStates` with `365 days`.
3. Index becomes 2.
4. Withdraw pays `1000 * 2 = 2000`.
5. Cash left is 0. The other depositor's shares are still 1000.
6. `2000 - 1000 = 1000` of the withdrawal is their deposit.

Control calls `updateStatesAsEndpoint(0)` and withdraws 1000. Cash left is 1000.

## Diagrams

```mermaid
flowchart TD
    A["Two deposits of 1000 at index 1"] --> B["Caller passes dt of one year"]
    B --> C["VULN: index doubles with no endpoint check"]
    C --> D["Withdraw pays 2000"]
    D --> E["Other depositor still has 1000 shares and 0 cash"]
    E --> F["Endpoint dt 0 pays 1000"]
```

## Impact

The caller receives 2000 USDC. Their fair balance at the real elapsed time is 1000 USDC. The other depositor's 1000 USDC is what makes up the difference, and it can no longer be withdrawn.

## Remediation

Add `onlyEndpoint` and pass `dt` from the endpoint's stored `lastUpdated`, not from the caller.

## Fix

**Restrict updateStates to the endpoint and reject a dt of 7 days or more.** `updateStates` gets
two checks before it touches the index: `msg.sender == endpoint`, the `onlyEndpoint` fix Vertex
shipped, and `dt < 7 days`, the bound Vertex's own `updateStates` starts with
([vertex-contracts `SpotEngineState.sol`](https://github.com/vertex-protocol/vertex-contracts/blob/e138181537bb023bd9d776016270a9362caad3c6/core/contracts/SpotEngineState.sol#L395-L397)).
No state variable, signature or other function changes.

```diff
     function updateStates(uint256 dt) external {
-        // @> VULN: any caller can pass dt. onlyEndpoint is missing.
+        require(msg.sender == endpoint, "onlyEndpoint"); // FIX: only the endpoint, which computes dt from its stored time
+        require(dt < 7 days, "invalid time"); // FIX: a single update can never cover a week or more
         index += index * dt / YEAR;
     }
```

**Why it stops the exploit.** The attack needs `updateStates(365 days)` to double the index from 1
to 2 so its 1000 shares withdraw 2000 USDC. In Vertex any caller other than the endpoint now
stops at the first check, and the endpoint passes the `dt` it computed from its stored tick time.
In this reduction the `Exploit` deploys the engine and names itself the endpoint, so the second
check is the one that bites here: 365 days is not below 7 days, the call reverts with
`invalid time`, and `run()` reverts with it. The index stays at 1, nothing is withdrawn and the
engine keeps both 1000 USDC deposits. The bound limits a single call only: in Vertex the endpoint
passes the real elapsed time, so the bound is a sanity limit. In this reduction the attacker holds
the endpoint role, so a caller that split the year into many calls just under 7 days would get
past it; against any other caller it is the access check (shown by
`test_patched_nonEndpointRejected`) that stops repeated calls.

**Provenance.** OtterSec recommended adding `onlyEndpoint` to `updateStates` of the spot and perp
engines, and the finding records it as fixed in #116 (not public). Vertex's published
`updateStates` (defined in `SpotEngineState.sol`, inherited by `SpotEngine`) is `external onlyEndpoint` and also requires
`dt < 7 * SECONDS_PER_DAY` (`ERR_INVALID_TIME`, the string `"ITI"`); the patch applies both
checks and spells the revert string out as `invalid time`. The `updateStatesAsEndpoint` helper
that the control test uses is left as it was.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro.sol](patch/src/test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro.sol);
[test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro_patch.sol](test/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_arbitrary_dt_withdraws_the_other_deposit` (control, original code) | PASS: caller withdraws 2000 USDC against a fair 1000, engine cash 0, other depositor still holds 1000 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `invalid time`; index stays 1, engine keeps 2000 USDC, caller withdrew nothing |
| `test_patched_nonEndpointRejected` (access check) | PASS: a non-endpoint caller reverts with `onlyEndpoint` for a 1-day and a 365-day `dt` |
| `test_patched_endpointUpdateAccruesInterest` (functionality) | PASS: endpoint update with dt 0 keeps index 1; 1 day and 7 days minus 1 second accrue interest (index 1.02197), 7 days reverts, honest withdraw pays 1021.970319 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed engine. "Go to the fix" stops on the `dt` check that rejects the
one-year update.

## How to reproduce

```bash
cd 48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48377-unauthorized-access-to-updatestates-ottersec-none-vertex-pro.md
- Vertex audit: https://vertexprotocol.io/
