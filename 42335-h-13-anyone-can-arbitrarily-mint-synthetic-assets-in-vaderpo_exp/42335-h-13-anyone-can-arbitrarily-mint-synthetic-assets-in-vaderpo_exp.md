# VaderPoolV2 `mintSynth` mints a victim's deposit to an attacker (arbitrary `from`)

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo.md -->

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/defi/frontrun · fake-account-substitution
>
> **Reproduction:** the test deploys the REAL, unmodified audited Vader dex-v2 contracts (`VaderPoolV2`, `BasePoolV2`, `SynthFactory`, `Synth`, `LPWrapper`, `LPToken`, `VaderMath`) vendored under `src/vader/` and runs the actual `mintSynth` exploit end to end. Only the opaque native/foreign ERC20s are minimal real tokens.

<!-- date: 2021-11 -->

## Root cause

`VaderPoolV2.mintSynth` is `external` and permissionless, yet it takes a caller-supplied `from` and pulls the native deposit from it:

```solidity
function mintSynth(IERC20 foreignAsset, uint256 nativeDeposit, address from, address to)
    external override nonReentrant supportedToken(foreignAsset) returns (uint256 amountSynth)
{
    nativeAsset.safeTransferFrom(from, address(this), nativeDeposit); // @> pulls from an ATTACKER-chosen address
    ...
    synth.mint(to, amountSynth);                                     // @> mints the synth to an ATTACKER-chosen address
}
```

The protocol intends users to interact through the router, so a user first `approve`s the pool and then calls `mintSynth` for themselves. Because `from` is unauthenticated, any account can watch the mempool for a pool approval and front-run the victim, calling `mintSynth(foreignAsset, nativeDeposit, from = victim, to = attacker)`. The victim's approved native is spent and the resulting synth is minted to the attacker. The fix (per the finding) is to remove `from` and transfer from `msg.sender`.

The exact audited source is vendored at [`src/vader/contracts/dex-v2/pool/VaderPoolV2.sol`](src/vader/contracts/dex-v2/pool/VaderPoolV2.sol) (`mintSynth`, L126-167).

## Exploit walkthrough (real numbers)

1. A legitimate LP seeds the `USDC` pair with 100 native / 100 foreign via the real `mintFungible`, so the synth price is non-zero.
2. The victim holds 10 VADER and `approve`s the pool (intending to mint a synth for themselves).
3. The attacker calls `mintSynth(USDC, 10e18, from = victim, to = attacker)`.
4. Result: the victim's **10 VADER** is pulled into the pool and **8.264 synth** (`calculateSwap(10, 100, 100)`) is minted to the attacker for free. The victim ends with 0 native and 0 synth.

```mermaid
sequenceDiagram
    participant V as Victim
    participant P as VaderPoolV2 (real)
    participant A as Attacker
    participant S as Synth (real)
    V->>P: approve(pool, max)  (intends to mint a synth later)
    A->>P: mintSynth(USDC, 10, from=Victim, to=Attacker)
    P->>V: safeTransferFrom(Victim, pool, 10 VADER)
    P->>S: mint(Attacker, 8.264)
    Note over A,S: Attacker receives 8.264 synth<br/>Victim loses 10 VADER
```

## Reproduction

```bash
_shared/run-poc/run_poc.sh 42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_exp -vvvvv
```

Expected: `1 passed`. The assertions in [`test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_exp.sol`](test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_exp.sol) verify the victim's native drops to 0 and the attacker receives the full minted synth amount.

## Fix

**Pull the `mintSynth` native deposit from `msg.sender`.** `mintSynth` still accepts `from` so the existing selector is unchanged, but `safeTransferFrom` now spends `msg.sender`. A caller can only move their own VADER. Storage layout is unchanged. `mintFungible` is not part of this patch.

```diff
     function mintSynth(
         IERC20 foreignAsset,
         uint256 nativeDeposit,
-        address from,
+        address /*from*/,
         address to
     )
         external
         override
         nonReentrant
         supportedToken(foreignAsset)
         returns (uint256 amountSynth)
     {
-        nativeAsset.safeTransferFrom(from, address(this), nativeDeposit);
+        nativeAsset.safeTransferFrom(msg.sender, address(this), nativeDeposit);
```

**Why it stops the exploit.** The attacker still calls `mintSynth(USDC, 10e18, from = victim, to = attacker)`. The pool now pulls from the attacker, who holds 0 VADER after seeding, so the token reverts with `ERC20: transfer amount exceeds balance`. The victim keeps 10 VADER, the pool keeps the 100 VADER seed, and no synth is minted.

**Provenance.** This is the mitigation recommended in [Code4rena H-13](https://code4rena.com/reports/2021-11-vader): stop trusting a caller-supplied `from` and transfer from `msg.sender`. Vader first disputed the finding, then confirmed on H-14/H-26 that synth mints should have been `onlyRouter`. The December 2021 contest code still pulled `from`, and `VaderRouterV2` has no `mintSynth` entry point, so `onlyRouter` alone would block honest mints in this PoC. No later shipped rewrite was found. The patch keeps the `from` parameter so the existing selector still enters `mintSynth`, and applies the recommended pull from `msg.sender`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo.sol](patch/src/test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo.sol); [test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_patch.sol](test/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attacker_steals_victim_deposit_and_mints_synth_to_self` (control, original code) | PASS: victim loses 10 VADER; attacker receives 8264462809917355371 synth |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts; victim keeps 10 VADER; pool keeps 100 VADER; no synth created |
| `test_patched_honestMintSynthStillWorks` (honest mint) | PASS: user mints 8264462809917355371 synth from their own 10 VADER; a stranger cannot spend that approval |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops on `safeTransferFrom`, which now spends `msg.sender`.

## Sources

- [AuditVault finding #42335](https://github.com/Auditware/AuditVault/blob/main/findings/42335-h-13-anyone-can-arbitrarily-mint-synthetic-assets-in-vaderpo.md)
- [code-423n4/2021-11-vader `VaderPoolV2.sol` (commit 607d2b9)](https://github.com/code-423n4/2021-11-vader/blob/607d2b9e253d59c782e921bfc2951184d3f65825/contracts/dex-v2/pool/VaderPoolV2.sol#L126-L167)
