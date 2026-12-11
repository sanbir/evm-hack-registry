# Ammplify: a fake pool is paid the maker's whole token balance

> **Vulnerability classes:** `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli.md -->
<!-- date: 2025-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000000 token0 and 250000 token1 moved from the maker to the attacker |
| **Vulnerable contract** | `Maker.uniswapV3MintCallback` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Unchecked pool address in the mint callback |

## TL;DR

`newMaker` takes a pool address and never checks that Uniswap V3 created it. `mint` stores that address as the pool guard and calls `pool.mint`. The callback pays `amount0Owed` and `amount1Owed` to `msg.sender`. The fake pool asks for the maker's entire balance of both tokens and forwards them to the attacker.

## Background

Sherlock's September 2025 Ammplify contest, issue 566. `Maker.newMaker` passes the user-supplied pool into `PoolLib.mint`, which tstores it and calls `IUniswapV3Pool.mint`. `uniswapV3MintCallback` only checks `msg.sender == poolGuard` and then `safeTransfer`s whatever the pool reports. The fix is to require the pool was created by the canonical factory. The protocol later fixed this in itos-finance/Ammplify pull 43.

## The vulnerable code

```solidity
_safeTransfer(pInfo.token0, activeMint, amount0Owed); // @> VULN
_safeTransfer(pInfo.token1, activeMint, amount1Owed);
```

`pInfo` is read from the same pool that chose `amount0Owed` and `amount1Owed`. The guard was set to that pool inside `mint`.

```diff
  function newMaker(address pool, ...) external {
+     require(factory.getPool(token0, token1, fee) == pool, "not a pool");
      _mint(pool, ...);
  }
```

## Root cause

The only authorization on the callback is "you are the address we just called." The user chooses that address, and the callback trusts the amounts and token addresses it returns.

## Preconditions

- The maker holds token balances. Here that is 1000000 token0 and 250000 token1, standing in for fees and unpaid liquidity.
- The caller can pass any contract as `pool`.

## Attack walkthrough

1. The attacker deploys a pool whose `token0` and `token1` are the maker's tokens.
2. `newMaker` is called with that pool. No factory check runs.
3. `mint` sets the guard and calls `pool.mint`.
4. The pool's `mint` calls back with the maker's full balances.
5. Both transfers land on the pool, which forwards them to the attacker. The maker's balances are 0.

## Diagrams

```mermaid
flowchart TD
    A["Maker holds 1000000 token0 and 250000 token1"] --> B["newMaker is called with an attacker pool"]
    B --> C["mint stores that pool as the guard and calls pool.mint"]
    C --> D["VULN: callback pays amount0Owed and amount1Owed to the pool"]
    D --> E["Pool forwards both balances to the attacker"]
    E --> F["Maker token balances are 0"]
```

## Impact

The attacker receives 1000000 token0 and 250000 token1 that were sitting on the maker. Those balances are the fees, penalties, and idle liquidity the report says can be taken. A factory check before the guard is set stops the callback from ever running against this contract.

## Remediation

Require `pool` equals `factory.getPool(token0, token1, fee)` before `tstore`, and keep the `msg.sender == poolGuard` check.

## Fix

**Accept only pools the Uniswap V3 factory created in newMaker.** `newMaker()` now asks the
factory for the pool at the given pool's `token0`/`token1` and reverts with `UnrecognizedPool`
unless the answer is that same address. This is the check Ammplify shipped: Sherlock lists the
fix as itos-finance/Ammplify PR 43, and the public release
([AmmplifyPublic `src/Pool.sol`](https://github.com/itos-finance/AmmplifyPublic/blob/main/src/Pool.sol))
has `newMaker()` call `pInfo.validate()`, which requires
`IUniswapV3Factory(factory).getPool(token0, token1, fee) == poolAddr`. The callback, `mint()` and
the rest of the contract are unchanged; the existing `attacker` storage slot stays where it was.

```diff
     bytes32 internal constant POOL_GUARD_SLOT = 0xA11F11F000000000000000000000000000000000000000000000000000000001;
     address public attacker;
+    address public immutable factory; // FIX: the Uniswap V3 factory whose pools this deployment accepts
+    uint24 public constant FEE = 3000; // the model's single fee tier
 
     constructor(address attacker_) {
         attacker = attacker_;
+        factory = address(new UniswapV3FactoryMini()); // stands in for the canonical factory set at deployment
     }
 
     function newMaker(address pool, int24 tickLower, int24 tickUpper, uint128 liquidity) external {
-        // No check that `pool` is a pool created by the Uniswap V3 factory.
+        require(IUniswapV3Factory(factory).getPool(IUniswapV3Pool(pool).token0(), IUniswapV3Pool(pool).token1(), FEE) == pool, "UnrecognizedPool"); // FIX: only factory-created pools
         _mint(pool, tickLower, tickUpper, liquidity);
     }
```

The patched file also appends a minimal `UniswapV3FactoryMini` and an honest `UniswapV3PoolMini`
after the PoC's contracts, so the model has a factory to check against.

**Why it stops the exploit.** The attack needs `mint()` to store the attacker's pool as the pool
guard and call it, so that the callback pays whatever that pool asks for. The factory has never
seen the attacker's pool and returns `address(0)` for its token pair, so `newMaker` reverts with
`UnrecognizedPool` before the guard is set or `pool.mint` is called. `run()` reverts, the maker
keeps its 1000000 token0 and 250000 token1, and the attacker and the fake pool get nothing.

**Provenance.** The check is the protocol's shipped fix. Adaptations for the model: the reduction
has no factory and the attacker's `Exploit` deploys the `Maker` (its constructor cannot change),
so the patched `Maker` creates the factory in its constructor, standing in for the canonical
factory Ammplify's diamond sets at deployment (`PoolValidation.initFactory`). The reduced pool
interface has no `fee()`, so the model checks one fee tier (3000); the shipped code reads the fee
from the pool, which gives the same result because a fake pool is never the factory's pool. The
shipped `validate()` also requires enough oracle observations on the pool; that is unrelated to
this bug and is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli.sol](patch/src/test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli.sol);
[test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli_patch.sol](test/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fake_pool_drains_both_tokens` (control, original code) | PASS: attacker ends with 1000000 token0 and 250000 token1, maker with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `UnrecognizedPool`; maker keeps 1000000 token0 and 250000 token1; the callback still rejects callers outside a mint |
| `test_patched_newMakerOnFactoryPoolStillWorks` (functionality) | PASS: `newMaker` on a factory-created pool mints 1000 liquidity, pays the pool exactly 1000 of each token, leaves the 100 of fees per token on the maker and clears the guard |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the factory check in `newMaker`
that now reverts.

## How to reproduce

```bash
cd 63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli_exp
forge test -vv
```

`test_exploit_fake_pool_drains_both_tokens` asserts the attacker holds both full balances and the maker holds neither. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63179-h-13-attackers-can-drain-the-protocol-tokens-sherlock-ammpli.md
- Sherlock issue 566: https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/566
- Callback: https://github.com/sherlock-audit/2025-09-ammplify/blob/main/Ammplify/src/facets/Pool.sol#L16-L22
- newMaker: https://github.com/sherlock-audit/2025-09-ammplify/blob/main/Ammplify/src/facets/Maker.sol#L31-L52
- Fix: https://github.com/itos-finance/Ammplify/pull/43
