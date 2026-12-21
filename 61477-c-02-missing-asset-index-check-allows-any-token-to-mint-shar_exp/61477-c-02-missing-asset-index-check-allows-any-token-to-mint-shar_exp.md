# Blueberry HyperVaultRouter — missing asset index check mints shares for any token

> **Vulnerability classes:** vuln/logic/wrong-condition · impact/loss-of-funds/direct-drain · check/missing-asset-validation

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar_exp.sol](test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `severity/high` · `sector/lending` · `sector/stable` · `platform/pashov` · `wrong-condition` · `wrong-state`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any unregistered ERC20 mints USDC-priced shares; attacker redeems real USDC |
| **Protocol** | Blueberry HyperVaultRouter |
| **Vulnerable code** | `deposit`: `assetIndexes[asset]` defaults to 0 == `USDC_SPOT_INDEX` |
| **Bug class** | Missing zero-index / unregistered-asset check |
| **Finding** | Pashov Audit Group Blueberry 2025-04-30 · #61477 · **C-02** |
| **Report** | [Blueberry-security-review_2025-04-30](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-04-30.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `deposit(asset, amount)` looks up `assetIndexes[asset]` and requires `_isAssetSupported`.
2. Unregistered tokens return mapping default `0`, and USDC is hardcoded as index `0`.
3. Attacker deposits a worthless ERC20, receives USDC-priced shares, redeems real USDC.

---

## The vulnerable code

```solidity
uint64 assetIndex_ = assetIndexes[asset];
require(_isAssetSupported(assetIndex_), "COLLATERAL_NOT_SUPPORTED"); // @> VULN
// FIX: require(assetIndex_ != 0 || asset == address(usdc), "not usdc");
```

---

## Root cause

The support check treats index `0` as always valid because USDC lives at `USDC_SPOT_INDEX = 0`. Solidity mappings return `0` for missing keys, so every unknown token is accepted as USDC.

## Preconditions

- Router has real USDC deposits (honest TVL).
- Attacker can mint/hold any ERC20 and call `deposit`.

## Attack walkthrough

1. Alice deposits 100 USDC → 100e18 shares; TVL = 100e18.
2. Bob deposits 100 worthless RND → check passes (index 0) → 100e18 shares; TVL still 100e18.
3. Bob redeems 100e18 shares → 50 USDC of Alice's deposit.

## Diagrams

```mermaid
sequenceDiagram
    participant Alice
    participant Router as HyperVaultRouter
    participant Bob
    Alice->>Router: deposit USDC 100
    Note over Router: TVL 100 shares 100
    Bob->>Router: deposit junk 100
    Note over Router: index default 0 treated as USDC
    Bob->>Router: redeem 100 shares
    Router-->>Bob: 50 USDC stolen
```

## Impact

Share supply inflates without TVL growth. Attackers convert worthless tokens into claims on real USDC, diluting honest depositors by 50% in the PoC.

## Sources

- [AuditVault finding #61477](https://github.com/Auditware/AuditVault/blob/main/findings/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.md)
- [Pashov Blueberry security review 2025-04-30](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-04-30.md)
- Reduced source: HyperVaultRouter.deposit / `_isAssetSupported` (Pashov Blueberry 2025-04-30)

## Fix

**Require index 0 deposits to be the registered USDC token.** `deposit` still reads
`assetIndexes[asset]` and still calls `_isAssetSupported`. When that index is
`USDC_SPOT_INDEX`, the asset must be `usdc`; otherwise the call reverts with
`INVALID_EVM_ADDRESS`. Storage layout and the `deposit` interface are unchanged. This is the
bind Blueberry shipped ([commit 6e0b7ac](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/6e0b7ac9ed24e050a1af1adb148452fbf90ce27c)):
after the support check, `deposit` requires `assetDetails[assetIndex_].evmContract == asset`.

```diff
         uint64 assetIndex_ = assetIndexes[asset];
         // Unregistered asset returns assetIndex_==0 (USDC), so check passes for any token
-        require(_isAssetSupported(assetIndex_), "COLLATERAL_NOT_SUPPORTED"); // @> VULN: index 0 default accepts any token as USDC
-        // FIX: require(assetIndex_ != 0 || asset == address(usdc), "not usdc");
-        //      require(_isAssetSupported(assetIndex_), "COLLATERAL_NOT_SUPPORTED");
+        require(_isAssetSupported(assetIndex_), "COLLATERAL_NOT_SUPPORTED");
+        // FIX: protocol requires assetDetails[index].evmContract == asset; index 0 is USDC in this model
+        require(assetIndex_ != USDC_SPOT_INDEX || asset == address(usdc), "INVALID_EVM_ADDRESS");
```

**Why it stops the exploit.** Alice's 100e8 USDC deposit still mints 100e18 shares. Bob's
junk token still reads `assetIndexes[junk] == 0`, so `_isAssetSupported` still passes. The new
require then fails because junk is not `usdc`, `deposit` reverts with `INVALID_EVM_ADDRESS`,
and `run()` rolls back. No junk is pulled, share supply stays 0, and the router holds 0 USDC
instead of paying out 50e8.

**Provenance.** Pashov C-02 recommended disallowing `assetIndex_ == 0` unless the asset is
USDC ([report](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-04-30.md)).
Blueberry applied a stronger bind in
[6e0b7ac](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/6e0b7ac9ed24e050a1af1adb148452fbf90ce27c)
("Add USDC specific logic to avoid various index issues"): `require(details.evmContract == asset, INVALID_EVM_ADDRESS)`.
The Pashov fixes-review commit is `d299166b968039bec4978fdd8a4c782d113dae9b`. This reduced
router has no `assetDetails` mapping; USDC is the immutable registered at index 0, so the
same bind is `assetIndex_ != USDC_SPOT_INDEX || asset == address(usdc)`. The commit's
`usdcSupported` flag and redeem-rate changes address other index issues and are not needed
for this PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.sol](patch/src/test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar.sol);
[test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar_patch.sol](test/61477-c-02-missing-asset-index-check-allows-any-token-to-mint-shar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 50e8 USDC stolen, TVL stays 100e18, share supply inflates to 200e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `INVALID_EVM_ADDRESS`; router USDC 0, share supply 0, nothing stolen |
| `test_patched_usdcDepositAndRedeemStillWork` (functionality) | PASS: USDC deposit mints 10e18 shares and redeem pays 10e8 USDC; a registered asset still deposits; junk deposit reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the index-0 bind that now reverts.
