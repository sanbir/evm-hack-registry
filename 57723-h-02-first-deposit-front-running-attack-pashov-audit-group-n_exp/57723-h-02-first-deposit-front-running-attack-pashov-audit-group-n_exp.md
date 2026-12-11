# Burve — First deposit front-running attack

> **Vulnerability classes:** frontrun-exposure · mev/frontrun · first-deposit

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — victim mints only 1 share; attacker captures donated + victim liquidity |
| **Protocol** | Burve single (ERC-4626-like share vault) |
| **Vulnerable code** | share mint with no dead-share floor / virtual offset |
| **Bug class** | First-depositor inflation / donation attack |
| **Finding** | Pashov Audit Group — Burve, Mar 2025 · #57723 · H-02 |
| **Report** | [Burve-security-review_2025-03-05](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-03-05.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Alice mints 1 wei liquidity → 1 share (no dead shares).
2. Alice donates 1e18 of liquidity tokens, inflating `totalNominalLiq`.
3. Charlie mints 2e18 → `shares = 2e18 * 1 / (1e18+1) = 1`.
4. Alice burns her share and extracts ≥1e18 of value including Charlie's deposit.

---

## The vulnerable code

```solidity
if (totalShares == 0) {
    shares = mintNominalLiq; // @> VULN: no dead-share floor
} else {
    shares = (mintNominalLiq * totalShares) / totalNominalLiq; // @> VULN
}
```

**Fix:** dead shares on first deposit, or virtual shares/assets (OZ ERC4626).

## Diagrams

```mermaid
sequenceDiagram
    participant Alice
    participant Burve
    participant Charlie

    Alice->>Burve: mint 1 wei liq → 1 share
    Alice->>Burve: donate 1e18
    Charlie->>Burve: mint 2e18 → 1 share
    Alice->>Burve: burn 1 share
    Note over Charlie: underwater vs deposit
```

## Impact

Victim loses the majority of their deposit to the first-depositor attacker.

## Fix

**Require the first mint to be at least 100 dead shares held by the vault.** The first `mint()`
into an empty Burve must now be at least `MIN_DEAD_SHARES` (100) shares, and it must be minted to
the Burve contract itself, where they can never be burned. Later mints, `burn()`, the storage
layout and the external interface are unchanged; the constant and the two errors are declared at
the end of the contract so the rest of the file keeps its line numbers. This is the fix Burve
shipped for this finding ([itos-finance/Burve commit 61419ff](https://github.com/itos-finance/Burve/commit/61419ff42e43ee945e22a9ac3e1b743248b306b3),
"[H-02] Add dead shares requirement to first mint", PR #42).

```diff
     function mint(address to, uint256 mintNominalLiq) external returns (uint256 shares) {
         if (totalShares == 0) {
-            // First deposit: 1:1 shares (no dead shares)
-            shares = mintNominalLiq; // @> VULN: no dead-share floor / virtual deposit
-            // FIX: dead shares / virtual offset (OZ ERC4626)
+            // FIX: the first mint has to be dead shares, burned by giving them to this contract.
+            shares = mintNominalLiq;
+            if (shares < MIN_DEAD_SHARES) revert InsecureFirstMintAmount(shares);
+            if (to != address(this)) revert InsecureFirstMintRecipient(to);
             token0.transferFrom(msg.sender, address(this), mintNominalLiq);
             token1.transferFrom(msg.sender, address(this), mintNominalLiq);
             totalNominalLiq = mintNominalLiq;
@@
         token0.transfer(msg.sender, liqOut);
         token1.transfer(msg.sender, liqOut);
     }
+
+    // FIX: dead-share floor for the first mint (Burve commit 61419ff, [H-02]).
+    uint256 private constant MIN_DEAD_SHARES = 100;
+    /// Thrown when the first mint is insufficient.
+    error InsecureFirstMintAmount(uint256 shares);
+    /// Thrown when the first mint is not deadshares.
+    error InsecureFirstMintRecipient(address recipient);
 }
```

**Why it stops the exploit.** The attack needs Alice to own the vault's only share, so that a
donation raises the price of that one share until Charlie's 2e18 deposit rounds down to 1 share.
With the fix, Alice's 1-wei first mint to herself reverts with `InsecureFirstMintAmount(1)`, and
the whole run unwinds: no shares exist, Charlie keeps his 10e18 of each token. Seeding the dead
shares first does not rescue the attack either: replaying mint 1 wei, donate 1e18, Charlie mints
2e18, burn on a vault that already holds 100 dead shares gives Charlie 201 shares instead of 1;
the donation mostly accrues to the dead shares, so Alice loses about 0.99e18 of token0 and
Charlie can still redeem about 1.997e18 of his 2e18.

**Provenance.** Pashov recommended dead shares or an OpenZeppelin-style virtual offset. Burve
chose dead shares, in the fixes-review commit listed in the Pashov report; the patch applies the
same two checks, the same constant (100) and the same error names to the PoC's reduced
`Burve.mint()`. As in Burve's deployment, someone (normally the deployer) has to make the
100-share seed mint to the contract before users deposit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n.sol](patch/src/test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n.sol);
[test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n_patch.sol](test/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Charlie gets 1 share for 2e18, Alice extracts at least 1e18 of token0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsecureFirstMintAmount(1)`; Alice and Charlie keep 10e18 of each token, no shares minted |
| `test_patched_firstMintMustBeDeadShares` | PASS: a 100-share first mint to a user reverts with `InsecureFirstMintRecipient` |
| `test_patched_honestMintAndBurnStillWork` | PASS: after the dead-share seed, 2e18 mints 2e18 shares and burns back to the full 10e18 of each token |
| `test_patched_donationAttackUnprofitable` | PASS: with dead shares, Charlie gets 201 shares (redeemable 1.9967e18), Alice loses 0.9901e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Burve. "Go to the fix" stops on the dead-share check that refuses
Alice's 1-wei first mint.

## Sources

- [AuditVault finding #57723](https://github.com/Auditware/AuditVault/blob/main/findings/57723-h-02-first-deposit-front-running-attack-pashov-audit-group-n.md)
- [Pashov Burve review 2025-03-05](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-03-05.md)
