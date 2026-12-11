# Sweep n Flip — Premature createPair creates unusable delegated pairs

> **Vulnerability classes:** vuln/logic/missing-check · impact/mev/frontrun · frozen-funds · dos-resistance

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt). PoC:
> [test/46466-premature-createpair-function-call-will-result-in-the-creati_exp.sol](test/46466-premature-createpair-function-call-will-result-in-the-creati_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46466-premature-createpair-function-call-will-result-in-the-creati.md -->
<!-- date: 2024-11 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — permanent DoS of legitimate ERC721-wrapper trading pairs |
| **Protocol** | Sweep n Flip (UniswapV2-NFT AMM) |
| **Vulnerable code** | `UniswapV2Factory.createPair` — marks unknown tokens as delegated |
| **Bug class** | CREATE2-precomputable wrapper address front-run → permanent delegated flag |
| **Finding** | Cantina — Sweep n Flip NFT AMM, Nov 2024 · #46466 · reporter **slowfi** |
| **Report** | [cantina_sweepnflip_nft_amm_november2024.pdf](https://cdn.cantina.xyz/reports/cantina_sweepnflip_nft_amm_november2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46466-premature-createpair-function-call-will-result-in-the-creati.md) |
| **Status** | Audit finding — fixed in uniswap-v2-nft PR 5 |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Wrapper addresses for ERC721 collections are CREATE2-predictable from the factory.
2. Ideal flow is `createWrapper` then `createPair`. An attacker can call `createPair(usdc, precomputedWrapper)` **before** the wrapper exists.
3. Because the address is not yet a registered wrapper, `createPair` marks the pair as **delegated** (external DEX).
4. Later `createWrapper` deploys at the same address, but the delegated flag is never cleared — the pair is permanently unusable on Sweep n Flip.

---

## The vulnerable code

```solidity
if (!isWrapper[token0] && !isWrapper[token1]) {
    delegates[token0][token1] = true; // @> VULN: marks precomputed (unregistered) wrapper as delegated forever
    delegates[token1][token0] = true;
}
```

**Fix:** require a registered wrapper (or matching extcodehash) before creating a native pair; or merge `createWrapper` + `createPair`.

---

## Root cause

`createPair` only checks the `isWrapper` registry, not whether an address is a CREATE2-precomputable future wrapper. Front-running `createWrapper` permanently poisons the pair as delegated.

## Preconditions

- Factory uses CREATE2 for WERC721 with a salt derived from the collection address.
- `createPair` is permissionless.
- Target NFT collections are known / enumerable (top collections are few).

## Attack walkthrough

1. Precompute `wrapper = CREATE2(factory, salt(collection), WERC721 initcode)`.
2. Call `createPair(usdc, wrapper)` — neither side is `isWrapper` yet → `delegates = true`.
3. Legitimate `createWrapper(collection)` deploys at the same address and sets `isWrapper`.
4. **HARM:** `delegates(usdc, wrapper)` remains true — Sweep n Flip native trading is DoS'd for that collection.

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Factory as UniswapV2Factory
    participant Honest as Honest user

    Attacker->>Factory: computeWrapperAddress(collection)
    Attacker->>Factory: createPair(usdc, precomputedWrapper)
    Note over Factory: isWrapper false → delegates = true
    Honest->>Factory: createWrapper(collection)
    Note over Factory: CREATE2 deploys at same address
    Honest->>Factory: try native trade on pair
    Note over Factory: pair stuck as delegated — DoS
```

## Impact

Denial of service for legitimate NFT-wrapper trading pairs. A handful of front-runs against top collections can brick the core product surface.

## Fix

**Refuse to delegate a pair unless both tokens are already deployed.** `createPair` keeps its
delegation branch, but before it writes the `delegates` flag it now requires both tokens to
have code. Nothing else changes: no storage, interface or wrapper logic. This is the check
Sweep n Flip's deployed factory carries in that branch
([`UniswapV2Factory.sol#L55`](https://github.com/sweep-n-flip/snf-contracts-public/blob/main/contracts/core/UniswapV2Factory.sol#L55),
reverting with `SweepnFlip: DELEGATION_RESTRICTED`).

```diff
-        // FIX: require isWrapper for NFT side, or merge createWrapper+createPair;
-        //      or verify extcodehash matches WERC721 bytecode before delegating.
+        // FIX: only deployed tokens can be delegated, so a not-yet-created wrapper address cannot be poisoned.
         if (!isWrapper[token0] && !isWrapper[token1]) {
-            delegates[token0][token1] = true; // @> VULN: marks precomputed (unregistered) wrapper as delegated forever
+            require(tokenA.code.length != 0 && tokenB.code.length != 0, "DELEGATION_RESTRICTED");
+            delegates[token0][token1] = true;
             delegates[token1][token0] = true;
         }
```

**Why it stops the exploit.** The attack relies on calling `createPair` with the CREATE2 address
of a wrapper that does not exist yet. That address has no code until `createWrapper` deploys
it, so the front-run `createPair(usdc, precomputedWrapper)` now reverts with
`DELEGATION_RESTRICTED` and no `delegates` flag is written in either direction. When the
wrapper is later created, `createPair` sees a registered wrapper and makes a native Sweep n Flip
pair. Pairs of two deployed ERC20s are still delegated as before.

**Provenance.** The finding says the issue was fixed in uniswap-v2-nft PR 5 and that Cantina
verified the fix; that repository is not public. Sweep n Flip's public mirror of the audited,
deployed contracts has the code-length check above in `createPair`'s delegation branch, and the
patch adds that same check to this PoC's reduced factory, with the PoC's short revert-string style.
Cantina's alternatives were to check the address against the wrapper bytecode, or to merge
`createWrapper` into `createPair`. The patch uses neither.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46466-premature-createpair-function-call-will-result-in-the-creati.sol](patch/src/test/46466-premature-createpair-function-call-will-result-in-the-creati.sol);
[test/46466-premature-createpair-function-call-will-result-in-the-creati_patch.sol](test/46466-premature-createpair-function-call-will-result-in-the-creati_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: pair created before the wrapper; `delegates(usdc, wrapper)` stays `true` after `createWrapper` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DELEGATION_RESTRICTED`; no pair, no delegated flag; `createWrapper` then `createPair` afterwards gives a native pair |
| `test_patched_wrapperThenPairIsNative` (honest NFT flow) | PASS: wrapper first, then pair: registered wrapper, pair not delegated |
| `test_patched_erc20PairStillDelegated` (ERC20 delegation) | PASS: a pair of two deployed ERC20s is still marked delegated both ways |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the new `require` in
`createPair`, where the precomputed wrapper address fails the code check.

## Sources

- [AuditVault finding #46466](https://github.com/Auditware/AuditVault/blob/main/findings/46466-premature-createpair-function-call-will-result-in-the-creati.md)
- [Cantina report — Sweep n Flip NFT AMM (Nov 2024)](https://cdn.cantina.xyz/reports/cantina_sweepnflip_nft_amm_november2024.pdf)
- Reduced C2 synthetic from finding-quoted `createPair` / CREATE2 wrapper flow (uniswap-v2-nft audited commit / PR 5 fix)
