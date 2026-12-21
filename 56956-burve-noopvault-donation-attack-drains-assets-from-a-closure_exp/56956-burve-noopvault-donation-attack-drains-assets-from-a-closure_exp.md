# Burve: `NoopVault` donation attack drains a Closure's assets

> **Vulnerability classes:** vuln/theft · vuln/erc4626-donation · mev/frontrun
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the bare `NoopVault` vertex vault is reproduced **verbatim** (marked `@>`) with faithful minimal `ERC20`/`ERC4626` doubles that mirror OpenZeppelin's exact virtual-shares accounting; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-04-burve-judging/issues/387 -->

## Root cause

`NoopVault` is a bare OpenZeppelin `ERC4626` vertex vault with no donation protection — it seeds no initial share supply and adds no meaningful virtual-share offset (`_decimalsOffset` defaults to `0`). An attacker can front-run the vault's first use, mint the only share for 1 wei, then donate assets directly to inflate the share price, so the first honest Closure deposit mints zero shares and is lost. The vulnerable contract, reproduced verbatim:

```solidity
// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.27;
import "openzeppelin-contracts/token/ERC20/extensions/ERC4626.sol";
import "openzeppelin-contracts/token/ERC20/ERC20.sol";

@>  contract NoopVault is ERC4626 {
    constructor(
        ERC20 asset,
        string memory name,
        string memory symbol
    ) ERC20(name, symbol) ERC4626(asset) {}
}
```

With no seeded supply and only the default `+1` virtual asset / `1` virtual share, the share-to-asset ratio is fully attacker-controllable on the first deposit.

## Why it's exploitable here

Following the finding's donation attack with the reproduction's concrete values:

1. The attacker front-runs the vault's first use: `deposit(1 wei)` mints the only share, so `totalSupply = 1` and `totalAssets = 1`.
2. The attacker donates `2e18` of the asset by a raw ERC20 `transfer` — no shares are minted, so `totalAssets` jumps to `2e18 + 1` while `totalSupply` stays `1`.
3. The honest Closure deposits `1e18`. `previewDeposit` computes `floor(1e18 × (1 + 1) / (2e18 + 1 + 1)) = floor(2e18 / (2e18 + 2)) = 0` shares.
4. The `1e18` still transfers into the vault, but the Closure holds `0` shares and redeems `0` — a full `1e18` loss. Repeated across every vertex, this drains the entire Closure.

## Attack path

```mermaid
flowchart TD
  S0["Approve the vault to pull"]
  S1["Deploy the drained asset token"]
  S2["Share conversion multiplies then divides"]
  S3["Convert deposit into vault shares"]
  S4["Honest deposit mints zero shares"]
  H["Closure loses its full 1e18 deposit — vault drained"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L50** — Approve the vault to pull: Setup: the ERC20 approve records an unlimited allowance so the vault can pull the caller's deposit — used for the attacker's 1-wei front-run.
2. **L84** — Deploy the drained asset token: Setup: the Exploit deploys the mintable BGT asset the attacker will front-run, donate into, and ultimately drain from the vault.
3. **L115** — Share conversion multiplies then divides: The vault's mulDiv forms assets × totalSupply, then divides by the donation-inflated totalAssets+1 — the math that floors the deposit to zero shares.
4. **L121** — Convert deposit into vault shares: previewDeposit routes through _convertToShares, valuing the 1e18 deposit against a totalAssets the attacker already inflated by a 2e18 donation.
5. **L137** — Honest deposit mints zero shares: The honest 1e18 deposit computes its shares BEFORE the asset transfers in, so the inflated price yields zero shares while the assets still move.
6. **L171** — Closure deposits into unguarded vault: Root cause: the honest Closure deposit enters the bare ERC4626 NoopVault (@> L159) with no virtual-share/donation guard, so its 1e18 mints zero shares.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 56956-burve-noopvault-donation-attack-drains-assets-from-a-closure_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: the attacker front-runs with 1 wei, donates 2e18, and the honest 1e18 Closure deposit mints **zero shares** and redeems nothing. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Give NoopVault a decimals offset of 2.** `NoopVault` now overrides `_decimalsOffset()` to return `2`, so ERC4626 share math uses `10 ** 2 = 100` virtual shares instead of the default `1`. Storage layout and the external interface are unchanged.

This is the fix Burve shipped ([commit 2460f2b](https://github.com/itos-finance/Burve/commit/2460f2bbaf59cf4fd294f9bcc69b573f81ef6aa5), [PR 79](https://github.com/itos-finance/Burve/pull/79)).

```diff
     ) ERC20(name, symbol) ERC4626(asset) {}
+
+    function _decimalsOffset() internal view override returns (uint8) {
+        return 2;
+    }
 }
```

**Why it stops the exploit.** The original vault minted 1 share for the attacker's 1-wei first deposit. After a 2e18 donation, `previewDeposit(1e18)` computed `floor(1e18 * 2 / (2e18 + 2)) = 0`, so the honest deposit transferred 1e18 in and minted nothing. With offset 2 the same 1-wei deposit mints 100 shares. The exploit's `require(attackerShares == 1, "front-run did not mint the first share")` then reverts, the donation and the honest deposit never run, and the sink holds 0 BGT. Replaying those same amounts against a fresh patched vault without that require, the honest 1e18 deposit mints 99 shares and redeems 993311036789297659 assets instead of 0.

**Provenance.** Sherlock H-7 recommended virtual assets/shares. Burve implemented that as `_decimalsOffset() == 2` on `NoopVault`. The patch adds that override verbatim. The PoC's ERC4626 double already converts with `totalSupply + 10 ** _decimalsOffset()`, matching OpenZeppelin.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure.sol](patch/src/test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure.sol); [test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure_patch.sol](test/56956-burve-noopvault-donation-attack-drains-assets-from-a-closure_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_noopVaultDonationAttack_drainsClosure` (control, original code) | PASS: 1-wei deposit mints 1 share; honest 1e18 deposit mints 0 shares and redeems 0; sink holds 1e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `front-run did not mint the first share`; vault empty, sink holds 0 |
| `test_patched_depositRedeemAndDonationLeaveShares` (functionality) | PASS: 1e18 deposit/redeem round-trips; after the same donation the honest deposit mints 99 shares and redeems 993311036789297659 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on `_decimalsOffset()` returning 2.
