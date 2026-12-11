# Royco ERC4626i — Missing permissions check in withdraw and redeem

> **Vulnerability classes:** vuln/access-control/missing-modifier · direct-drain · reward-accounting

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt). PoC:
> [test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i_exp.sol](test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.md -->
<!-- date: 2024-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can redeem any owner's shares and steal underlying |
| **Protocol** | Royco — ERC4626i |
| **Vulnerable code** | `ERC4626i.redeem` / `withdraw` — no owner/allowance check |
| **Bug class** | Missing access control on share burn / asset transfer |
| **Finding** | Cantina — Royco, Aug 2024 · #46674 · reporter **Kurt Barry** |
| **Report** | [cantina_royco_august2024.pdf](https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.md) |
| **Status** | Acknowledged — ERC4626i being rewritten |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. ERC-4626 `redeem(shares, receiver, owner)` must require `msg.sender == owner` or sufficient allowance.
2. Royco's `ERC4626i` omits that check entirely.
3. An attacker calls `redeem(bobShares, attacker, bob)` and receives Bob's underlying assets.
4. Bob's shares are burned; vault is drained of Bob's deposit.

---

## The vulnerable code

```solidity
function redeem(uint256 shares, address receiver, address owner) public returns (uint256 assets) {
    balanceOf[owner] -= shares; // @> VULN: no msg.sender==owner / allowance check
    totalSupply -= shares;
    assets = shares;
    asset.transfer(receiver, assets);
}
```

**Fix (solmate ERC4626):**

```solidity
if (msg.sender != owner) {
    uint256 allowed = allowance[owner][msg.sender];
    if (allowed != type(uint256).max) allowance[owner][msg.sender] = allowed - shares;
}
```

---

## Root cause

Share-burn path lacks the standard ERC-4626 authorization check.

## Preconditions

- Victim holds vault shares (deposited assets).
- Attacker has no allowance from victim (or any role).

## Attack walkthrough

1. Bob deposits 1 ether of underlying → 1 ether shares.
2. Alice calls `redeem(1 ether, alice, bob)` with no allowance.
3. Vault burns Bob's shares and transfers 1 ether underlying to Alice.
4. **HARM:** full deposit stolen.

## Diagrams

```mermaid
sequenceDiagram
    participant Bob
    participant Vault as ERC4626i
    participant Alice

    Bob->>Vault: deposit 1 ether
    Note over Vault: bob shares = 1e18
    Alice->>Vault: redeem 1e18 alice bob
    Note over Vault: no allowance check
    Vault-->>Alice: 1 ether underlying
    Note over Bob: shares = 0, funds stolen
```

## Impact

Direct theft of any depositor's underlying assets by any external account.

## Fix

**Require the owner or an allowance before redeem and withdraw burn shares.** When the caller is
not `owner`, `redeem` and `withdraw` now read `allowance[owner][msg.sender]`, revert with
`NotOwnerOfVaultOrApproved()` if it is smaller than the shares to burn, and spend it unless it is
unlimited. This is the check Royco shipped in `WrappedVault`, the rewrite that replaced `ERC4626i`
([WrappedVault.sol](https://github.com/roycoprotocol/royco/blob/d55b71c27a7d3b290e7a8d66959f2c9fdb9e362b/src/WrappedVault.sol#L550-L583)).
The storage layout and the external interface are unchanged; the vault only gains the error.

```diff
     mapping(address => mapping(address => uint256)) public allowance;
-
+    error NotOwnerOfVaultOrApproved(); // FIX: Royco WrappedVault's error for an unapproved caller
     constructor(MockERC20 asset_) {
```

```diff
-    /// @notice Redeem shares from `owner` to `receiver`. MISSING owner/allowance check.
+    /// @notice Redeem shares from `owner` to `receiver`. The caller must be the owner or approved.
     function redeem(uint256 shares, address receiver, address owner) public returns (uint256 assets) {
-        // FIX (solmate ERC4626):
-        //   if (msg.sender != owner) {
-        //       uint256 allowed = allowance[owner][msg.sender];
-        //       if (allowed != type(uint256).max) allowance[owner][msg.sender] = allowed - shares;
-        //   }
-        balanceOf[owner] -= shares; // @> VULN: no msg.sender==owner / allowance check — anyone burns owner shares
+        if (msg.sender != owner) { // FIX: check the caller is the owner or has been approved by the owner
+            uint256 allowed = allowance[owner][msg.sender];
+            if (shares > allowed) revert NotOwnerOfVaultOrApproved();
+            if (allowed != type(uint256).max) allowance[owner][msg.sender] = allowed - shares;
+        }
+        balanceOf[owner] -= shares; // burns only shares the caller owns or was approved for
         totalSupply -= shares;
         assets = shares; // 1:1
         asset.transfer(receiver, assets);
     }
 
-    /// @notice Withdraw assets from `owner` to `receiver`. Same missing check.
+    /// @notice Withdraw assets from `owner` to `receiver`. Same owner/allowance check as redeem.
     function withdraw(uint256 assets, address receiver, address owner) public returns (uint256 shares) {
         shares = assets;
-        balanceOf[owner] -= shares; // @> VULN: same missing permissions check as redeem
+        if (msg.sender != owner) { // FIX: same check as redeem
+            uint256 allowed = allowance[owner][msg.sender];
+            if (shares > allowed) revert NotOwnerOfVaultOrApproved();
+            if (allowed != type(uint256).max) allowance[owner][msg.sender] = allowed - shares;
+        }
+        balanceOf[owner] -= shares; // burns only shares the caller owns or was approved for
         totalSupply -= shares;
         asset.transfer(receiver, assets);
     }
```

**Why it stops the exploit.** The attack is a single `redeem(1e18, alice, bob)` from an account Bob
never approved. With the fix the caller is not the owner, `allowance[bob][alice]` is 0, and 1e18
shares exceed it, so `redeem` reverts with `NotOwnerOfVaultOrApproved()` before any share is burned
or any token moves. `run()` reverts with it: the attacker ends with 0 MOCK, Bob keeps his 1e18
shares and the vault keeps his 1 ether deposit.

**Provenance.** Cantina recommended solmate's allowance check for both functions. Royco
acknowledged the finding as won't-fix because `ERC4626i` was being rewritten; the rewrite,
`WrappedVault`, gates `withdraw` and `redeem` with that check plus an explicit
`if (shares > allowed) revert NotOwnerOfVaultOrApproved();`. The patch applies that check to both
functions of this PoC's reduced 1:1 vault (where `withdraw` burns `shares == assets`). Solmate's
version, quoted in the PoC's comment and above, stops the attack too, through the checked
subtraction underflowing (`Panic(0x11)`); the explicit check gives the clearer error.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.sol](patch/src/test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.sol);
[test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i_patch.sol](test/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker redeems Bob's 1e18 shares and receives 1 ether; Bob's shares 0, vault empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotOwnerOfVaultOrApproved()`; attacker 0 MOCK, Bob keeps 1e18 shares, vault keeps 1 ether |
| `test_patched_unapprovedCallersCannotBurnShares` | PASS: `withdraw` without allowance and `redeem` of 0.5 ether against a 0.4 ether allowance both revert; Bob's shares and the allowance unchanged |
| `test_patched_ownerAndApprovedSpenderCanRedeem` | PASS: the owner redeems and withdraws his own shares; an approved spender redeems 1 ether (allowance 1.5 → 0.5) and withdraws 0.5 ether under an unlimited approval (not spent); the vault pays out exactly the 3 ether deposited |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the allowance check in `redeem` that
now reverts.

## Sources

- [AuditVault finding #46674](https://github.com/Auditware/AuditVault/blob/main/findings/46674-missing-permissions-check-in-withdraw-and-redeem-functions-i.md)
- [Cantina report — Royco (Aug 2024)](https://cdn.cantina.xyz/reports/cantina_royco_august2024.pdf)
- Reduced C2 synthetic from finding PoC (`iVault.redeem(amount, alice, bob)`)
