# ManifestFinance: The first depositor into a fresh (totalSupply==0) sUSH vault receives 0 shares for a posit

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t.md -->

## Root cause

The first depositor into a fresh (totalSupply==0) sUSH vault receives 0 shares for a positive 100 USH deposit after an attacker directly transfers 100 USH into the empty vault, so the victim's 100 USH is pulled in against 0 shares and permanently locked.

```solidity
    }

    function _convertToShares(uint256 assets) internal view returns (uint256 shares) {
        shares = Math.mulDiv(assets, totalSupply + 10 ** decimalsOffset, totalAssets() + 1); // @> shares = assets*(totalSupply+decimalsOffset)/(totalAssets+1): a direct USH transfer inflates totalAssets() so the first depositor floors to 0 shares
    }

```

## Why it's exploitable here

The first depositor into a fresh (totalSupply==0) sUSH vault receives 0 shares for a positive 100 USH deposit after an attacker directly transfers 100 USH into the empty vault, so the victim's 100 USH is pulled in against 0 shares and permanently locked.

## Attack path

```mermaid
flowchart TD
  S0["Share token name field"]
  S1["Vault total supply state"]
  S2["Share balances mapping"]
  S3["totalAssets reads raw balance"]
  S4["Share formula rounds to zero"]
  H["The first depositor into a fresh (totalSupply==0) sUSH vault receives "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L38** — Share token name field: Setup: declares the sUSH share token's `name` metadata.
2. **L41** — Vault total supply state: Setup: `totalSupply` is 0 on a fresh vault — the empty-state precondition the attack requires.
3. **L42** — Share balances mapping: Setup: `balanceOf` tracks each account's sUSH share holdings.
4. **L99** — totalAssets reads raw balance: `totalAssets()` returns the vault's live USH balance, so an attacker's direct token transfer inflates it with no shares minted.
5. **L103** — Share formula rounds to zero: Root-cause bug: with `totalSupply==0` and an attacker-donated USH balance inflating `totalAssets()`, `mulDiv` floors the victim's shares to 0.
6. **L111** — Deposit entrypoint: `deposit` pulls `assets` USH from the victim and mints the shares computed above — here 0, locking the funds.
7. **L127** — Underlying token balances mapping: Setup: another `balanceOf` mapping — this one on the USH token being deposited.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **The first depositor into a fresh (totalSupply==0) sUSH vault receives 0 shares for a positive 100 USH deposit after an attacker directly tra**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Reject a deposit that would mint zero shares.** `StakedUSH.deposit()` now reverts with
`ZeroShares()` when `_convertToShares()` rounds the deposit down to 0 shares, before the USH is
pulled in. The pricing formula, the storage layout and the external interface are unchanged;
the only other edit is the `@dev` comment that described the missing check.

```diff
     /// @notice Deposit `assets` USH and mint sUSH to `receiver`.
-    /// @dev BUG: no `require(shares > 0)` — a zero-share deposit still pulls the
-    ///      assets in, locking the depositor's funds. Shares are priced on the
+    /// @dev FIX: a deposit that prices to zero shares reverts before the assets
+    ///      are pulled in, so no funds are locked. Shares are priced on the
     ///      PRE-transfer balance (OZ previewDeposit semantics), so an attacker's
     ///      prior direct transfer floors the first depositor's shares to 0.
     function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
         shares = _convertToShares(assets);
+        if (shares == 0) revert ZeroShares(); // FIX: reject zero-share deposits.
         ush.transferFrom(msg.sender, address(this), assets);
         totalSupply += shares;
         balanceOf[receiver] += shares;
     }
+
+    error ZeroShares();
 }
```

**Why it stops the exploit.** The attacker's direct 100 USH transfer still makes `totalAssets()`
100e18 while `totalSupply` is 0, so the victim's 100 USH deposit still prices to
`100e18 * 1 / (100e18 + 1) = 0` shares. The new check reverts with `ZeroShares()` before
`transferFrom`, so the victim's 100 USH never enters the vault and nothing is locked. A deposit
that prices to at least one share is accepted as before.

**Provenance.** The Kann report
([ManifestFinance security review](https://github.com/Kann-Audits/Kann-Audits/blob/main/reports/md-format/ManifestFinance-security-review_2025-08-26.md))
gives no recommendation and no fix commit; the team response is only "Fixed." and the StakedUSH
source is not public. The report says the zero-share deposit should revert, so the patch adds
that check. It is the same guard as the PoC's own `StakedUSHFixed` control contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t.sol](patch/src/test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t.sol);
[test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t_patch.sol](test/62715-c-01-first-deposit-can-result-in-zero-shares-due-to-direct-t_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_firstDepositZeroShares_locksFunds` (control, original code) | PASS: 100 USH deposited, 0 shares minted, vault holds 200 USH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ZeroShares()`; nothing locked |
| `test_patched_donatedVaultDepositKeepsVictimFunds` (same scenario, real victim) | PASS: deposit reverts, victim keeps 100 USH, vault holds only the 100 USH donation |
| `test_patched_depositsStillMintShares` (functionality) | PASS: first deposit mints 1:1 (100e18), second deposit mints 50e18, a 300 USH deposit after a donation mints 2 shares |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the zero-share check that now reverts.
