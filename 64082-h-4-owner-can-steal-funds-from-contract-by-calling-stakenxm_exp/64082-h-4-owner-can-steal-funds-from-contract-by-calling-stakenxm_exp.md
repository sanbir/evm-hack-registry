# Fake staking pool is accepted by stakeNxm — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.md -->
<!-- date: 2025-08 -->

**AuditVault finding:** `64082` · `H-4: Owner can steal funds from contract by calling stakeNxm() with fake pool address`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Fake staking pool is accepted by stakeNxm |
| **Protocol** | [[stETH]] by EaseDeFi |
| **Finding** | AuditVault #64082 |
| **Report** | [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses a vulnerability found in the stNXM contract, which allows the contract owner to steal funds from the contract. The bug was found by multiple individuals and can be exploited by passing a fake staking pool address to the _stakeNxm() function and setting the owner as the fee beneficiary. This allows the owner to inflate rewards and withdraw all funds from the contract. The root cause of the bug is that the owner can pass any address to the _stakeNxm() function without validation. The impact of this bug is that the owner can steal funds from the contract. The protocol team has fixed this issue in a recent commit. To mitigate this issue, it is recommended to ensure that the pool address is valid in the _stakeNxm() function.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.sol.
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

**Stake only into the pool fixed at initialization, not a caller-supplied address.** `stakeNxm`
loses its pool-address parameter: this is the fix EaseDeFi shipped
([stNXM-Contracts commit 448a741](https://github.com/EaseDeFi/stNXM-Contracts/commit/448a741b44d3588c490b62134ca9e330e270a8ed)),
where `stakeNxm(_amount, _trancheId, _requestTokenId)` stakes into `tokenIdToPool[_requestTokenId]`
and the pool addresses are set once in `initializeExternals`. In this single-pool model the
`pool` slot plays `tokenIdToPool`: the patched `StNXM` sets it once at construction to the same
hardcoded Nexus Mutual pool (`STAKING_POOL`, a constant), and `stakeNxm(amount)` stakes into it.
The storage layout and `getRewards()` are unchanged.

```diff
-contract StNXM { uint256 public wrapped=1000; address public pool; function stakeNxm(uint256 amount,address poolAddress) external { wrapped-=amount; pool=poolAddress; IStakingPool(poolAddress).depositTo(amount); } function getRewards() external returns(uint256){uint256 r=IStakingPool(pool).withdraw(7); wrapped+=r; return r;} }
+contract StNXM { uint256 public wrapped=1000; address public pool; address public constant STAKING_POOL=0x5A44002A5CE1c2501759387895A3b4818C3F50b3; constructor(){ pool=STAKING_POOL; } function stakeNxm(uint256 amount) external { wrapped-=amount; IStakingPool(pool).depositTo(amount); } function getRewards() external returns(uint256){uint256 r=IStakingPool(pool).withdraw(7); wrapped+=r; return r;} }
```

The patched copy of the PoC's `Exploit` still sends the same `stakeNxm(uint256,address)` calldata.
It goes through a one-function interface, because the patched contract no longer declares that
function:

```diff
-        staker.stakeNxm(100,address(fake)); reward=staker.getRewards(); harmed=reward==1000; emit Proof(reward); require(harmed,"pool validated"); }
+        IStNXMV1(address(staker)).stakeNxm(100,address(fake)); reward=staker.getRewards(); harmed=reward==1000; emit Proof(reward); require(harmed,"pool validated"); }
 }
+
+// The pre-fix entry point. The attacker keeps sending the same calldata (same selector and
+// arguments) as in the vulnerable run; the patched StNXM no longer takes a pool address.
+interface IStNXMV1 { function stakeNxm(uint256 amount,address poolAddress) external; }
```

**Why it stops the exploit.** The attack needs `StNXM` to record a pool chosen by the caller, so
that `getRewards()` books whatever that pool's `withdraw` returns (1000 in the vulnerable run,
taking `wrapped` from 900 to 1900). With the fix no pool address is taken from the caller:
`StNXM` has no function for the old selector and no fallback, so `stakeNxm(100, fakePool)`
reverts with empty data and `run()` reverts with it. The fake pool is never recorded,
`wrapped` stays at 1000 and no reward is booked.

**Provenance.** The Sherlock finding (issue 251) recommends validating the pool address in
`stakeNxm`; EaseDeFi instead removed the parameter, and the patch follows that. The real fix also
keeps the `_trancheId`/`_requestTokenId` arguments, which this model does not have. An `onlyOwner`
check would not change this PoC's outcome: the `Exploit` deploys `StNXM` itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.sol](patch/src/test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.sol);
[test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm_patch.sol](test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the fake pool is recorded; `getRewards()` books 1000, `wrapped` 900 → 1900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data on `stakeNxm(100, fakePool)`; reward 0, no harm recorded |
| `test_patched_cannotRedirectToFakePool` | PASS: a direct `stakeNxm(uint256,address)` call fails; `pool` stays `STAKING_POOL`, `wrapped` stays 1000 |
| `test_patched_stakeAndRewardsThroughRealPool` | PASS: staking 100 reaches the pool fixed at initialization (`wrapped` 900); `getRewards()` books its real reward of 3 (`wrapped` 903) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `StNXM`. "Go to the fix" stops on the `stakeNxm` call, which now
reverts.

## How to reproduce

```bash
cd evm-hack-registry/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.md)
- [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging)
- [Synthetic test](test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.sol)

*Reference: https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging*
