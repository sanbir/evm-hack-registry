# Predictable token address enables liquidity front-run — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/defi/sandwich-attack
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57870-h-03-predictable-token-deployment-address-enables-liquidity.md -->
<!-- date: 2025-01 -->

**AuditVault finding:** `57870` · `[H-03] Predictable Token Deployment Address Enables Liquidity Pool Exploit in `finalize()` in `DaosLive``

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Predictable token address enables liquidity front-run |
| **Protocol** | Daoslive |
| **Finding** | AuditVault #57870 |
| **Report** | [https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57870-h-03-predictable-token-deployment-address-enables-liquidity.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This report describes a high-risk bug that allows an attacker to manipulate the deployment of a contract called `DaosToken` within the `DaosLive` contract. This predictability enables a front-running attack, which can result in a loss of protocol funds and a collapse in the token's value on Uniswap. The bug has been fixed by using a more secure method called `CREATE2` with a salt.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/57870-h-03-predictable-token-deployment-address-enables-liquidity.sol.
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

**Deploy the token with CREATE2 and a salt only the owner supplies.** `DaosLive.finalize` now takes a
`bytes32 salt`, may only be called by the owner (the deployer in this reduction), and deploys the token
with `new DaosToken{salt: salt}()`, as the [Shieldify report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
recommends for H-03. The `token` storage slot is unchanged; the owner is an immutable, not storage.

```diff
-contract DaosLive { address public token; function finalize() external returns(address){ token=address(uint160(uint256(keccak256(abi.encodePacked(msg.sender,uint256(1)))))); return token; } }
+contract DaosLive { address public token; address public immutable owner = msg.sender; function finalize(bytes32 salt) external returns(address){ require(msg.sender==owner,"not owner"); token=address(new DaosToken{salt: salt}()); return token; } } // FIX: CREATE2 with the owner's salt
```

The patched copy of the PoC's `Exploit` still sends the same no-salt `finalize()` calldata. It goes
through a one-function interface, because the patched contract no longer declares that function:

```diff
-        address deployed=live.finalize(); harmed=seeded&&deployed==predicted; emit Proof(harmed); require(harmed,"address unpredictable"); }
+        address deployed=IDaosLiveV1(address(live)).finalize(); harmed=seeded&&deployed==predicted; emit Proof(harmed); require(harmed,"address unpredictable"); }
```

**Why it stops the exploit.** The attack needs the token address before finalization, so the attacker
can create and seed a pool for it. With the fix the address is the CREATE2 address of DaosLive, the
owner's salt and the token's init code. Without the salt it cannot be computed, and only the owner can
pick the salt. In the replayed attack the no-salt `finalize()` matches no function and there is no
fallback, so the call reverts with empty data and `run()` reverts with it: no token is produced at the
precomputed address (`0xB2Db8153bEFb9d8380Df70c26c8A16dc2C227F21` in the vulnerable run) and `harmed`
stays `false`.

**Provenance.** The report's recommendation is CREATE2 with a salt the DaosLive owner controls; the
team response is "Fixed" and the report names a fixes-review commit (`f65c39d`) in the private
`ED3N-Ventures/daoslive-sc` repository, so the shipped code could not be checked. The patch implements
the recommendation. The reduction's `finalize()` has no access control, so the patch adds an owner
check: a salt that any caller can choose would be as predictable as the CREATE nonce. The owner should
pick a salt that is not public before the finalization transaction. If that transaction goes through
the public mempool, the salt is visible there and a front-runner can still create the pool in the same
block, so a private submission is still advisable.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57870-h-03-predictable-token-deployment-address-enables-liquidity.sol](patch/src/test/57870-h-03-predictable-token-deployment-address-enables-liquidity.sol);
[test/57870-h-03-predictable-token-deployment-address-enables-liquidity_patch.sol](test/57870-h-03-predictable-token-deployment-address-enables-liquidity_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `finalize()` returns the precomputed address `0xB2Db…7F21`, `Proof(frontRun: true)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data on the no-salt `finalize()` call; `harmed` and `seeded` stay `false` |
| `test_patched_ownerFinalizeDeploysTokenAtSaltedAddress` | PASS: the owner's `finalize(salt)` deploys the token at the CREATE2 address for that salt, which differs from the nonce-based CREATE address and from the old prediction |
| `test_patched_nonOwnerCannotPickSalt` | PASS: another account's `finalize(salt)` reverts with `not owner`; no token is deployed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed DaosLive. "Go to the fix" stops on the `finalize()` call, which now
reverts.

## How to reproduce

```bash
cd evm-hack-registry/57870-h-03-predictable-token-deployment-address-enables-liquidity_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/57870-h-03-predictable-token-deployment-address-enables-liquidity.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57870-h-03-predictable-token-deployment-address-enables-liquidity.md)
- [https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md)
- [Synthetic test](test/57870-h-03-predictable-token-deployment-address-enables-liquidity.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/DaosLive-Security-Review.md*
