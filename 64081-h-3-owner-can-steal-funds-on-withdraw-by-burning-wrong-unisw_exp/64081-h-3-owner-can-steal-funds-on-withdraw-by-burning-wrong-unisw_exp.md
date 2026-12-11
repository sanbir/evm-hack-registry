# Owner burns liquidity from an arbitrary NFT position — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/logic/state-update
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.md -->
<!-- date: 2025-08 -->

**AuditVault finding:** `64081` · `H-3: Owner can steal funds on withdraw by burning wrong Uniswap V3 position liquidity`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Owner burns liquidity from an arbitrary NFT position |
| **Protocol** | [[stETH]] by EaseDeFi |
| **Finding** | AuditVault #64081 |
| **Report** | [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report discusses an issue found in the stNXM contract, where the owner is able to steal funds from the vault and the protocol is unable to recover them. The bug was found by two users, blockace and elolpuer. The root cause of the bug is that the decreaseLiquidity() function does not check if the tokenId is valid for the wNxm/stNxm pool, allowing the owner to burn vault-held shares and gain more assets. The attack path involves the owner creating a withdrawal request and then using a different Uniswap V3 pool to call decreaseLiquidity() and burn shares belonging to others. This results in the owner being able to withdraw more assets and other users losing their ability to finalize withdrawals. The impact of this bug is that the owner can steal tokens from the vault and other users may lose their tokens. The protocol team has fixed this issue in a recent commit. To mitigate this i

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.sol.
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

**Only unwind positions whose pool holds the vault's stNXM.** `decreaseLiquidity` now starts
with a check that the position's pool contains the vault's own token, so a position from any
other pool is rejected. This is the check EaseDeFi shipped in `stNXM.decreaseLiquidity`
([commit 8071708](https://github.com/EaseDeFi/stNXM-Contracts/commit/807170825a6b993412c51e569cd35a191842685e)),
with the same revert string. The synthetic model gains one mapping (each position's `token0`,
appended after `liquidity`) and a registered vault position; the function's signature is unchanged.

```diff
-contract PositionManager { mapping(uint256=>uint256) public liquidity; constructor(){liquidity[1]=1000;} function decreaseLiquidity(uint256 tokenId,uint128 amount) external returns(uint256){ uint256 l=liquidity[tokenId]; require(l>=amount,"liquidity"); liquidity[tokenId]=l-amount; return amount; } }
+contract PositionManager { mapping(uint256=>uint256) public liquidity; constructor(){liquidity[1]=1000; liquidity[2]=1000; token0[2]=address(this);}
+    // FIX (EaseDeFi 8071708): each position records its pool's token0. Position 2 is the vault's own wNXM/stNXM position (stNXM, here
+    // address(this), is token0); position 1 is an arbitrary position from another pool. Only positions whose pool holds stNXM can be unwound.
+    mapping(uint256=>address) public token0;
+    function decreaseLiquidity(uint256 tokenId,uint128 amount) external returns(uint256){ require(token0[tokenId]==address(this),"Dex token ID is not valid."); uint256 l=liquidity[tokenId]; require(l>=amount,"liquidity"); liquidity[tokenId]=l-amount; return amount; } }
```

**Why it stops the exploit.** The attack unwinds position 1, a position whose pool does not
contain stNXM, with `decreaseLiquidity(1, 1000)`. In the real contract that is what lets the
owner burn stNXM the vault holds for pending withdrawals. With the fix the call reverts with
`Dex token ID is not valid.` before any liquidity is removed: position 1 keeps its 1000, `run()`
reverts, `stolen` stays 0 and no `Proof` event is emitted. The vault's own stNXM position can
still be unwound as before.

**Provenance.** Sherlock issue 176 recommends checking that `tokenId` belongs to the wNXM/stNXM
pool. EaseDeFi's fix reads `token0`/`token1` from `nfp.positions(tokenId)` and requires the
stNXM side to be the stNXM contract itself; its own comment says this does not pin the exact
pool but makes sure the stNXM it burns was really withdrawn from the position. The PoC has no
real position manager: its `PositionManager.decreaseLiquidity(uint256,uint128)` stands in for
`stNXM.decreaseLiquidity`, so the patch stores each position's `token0` (stNXM, modelled as
`address(this)`, is token0) and runs the same `require` at the top of the function rather than
after the burn (the whole call reverts either way). The constructor also registers position 2 as
the vault's own stNXM position so the patched model has an honest position to unwind.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.sol](patch/src/test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.sol);
[test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw_patch.sol](test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `decreaseLiquidity(1, 1000)` removes all 1000 liquidity of position 1, `Proof(1000)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Dex token ID is not valid.`; position 1 keeps 1000, `stolen` is 0 |
| `test_patched_vaultPositionStillDecreases` (functionality) | PASS: the vault's stNXM position unwinds 400 then 600 to 0; over-withdrawing still reverts with `liquidity` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `decreaseLiquidity(1, 1000)` call
that now reverts.

## How to reproduce

```bash
cd evm-hack-registry/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.md)
- [https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging](https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging)
- [Synthetic test](test/64081-h-3-owner-can-steal-funds-on-withdraw-by-burning-wrong-unisw.sol)

*Reference: https://github.com/sherlock-audit/2025-11-stnxm-by-easedefi-judging*
