# InfiniFi — StakedToken holders can circumvent restriction by approving another address to withdraw

> **Vulnerability classes:** token-approval-flow · access-control/broken-logic · privilege-escalation/role-bypass

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/55053-…_exp.sol](test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.md -->
<!-- date: 2025-03 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/spearbit` · `severity/high` · genome: `token-approval-flow` · `access-roles` · `access-control/broken-logic` · `privilege-escalation/role-bypass`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — transfer/withdraw restriction on staked shares is bypassed via ERC-20 approve + third-party withdraw |
| **Protocol** | InfiniFi Contracts — `StakedToken._withdraw` / `_update` |
| **Vulnerable code** | `_withdraw` checks ActionRestriction on `caller` only; `_update` skips checks on burns |
| **Bug class** | Incomplete restriction surface / approval-path bypass |
| **Finding** | Spearbit — InfiniFi, March 2025 · #55053 · reporter **R0bert** |
| **Report** | [InfiniFi-Spearbit-Security-Review-March-2025.pdf](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.md) |
| **Fix** | commit `913960a9` — also validate `owner` is not restricted |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Alice holds siUSD and is action-restricted (cannot transfer/withdraw).
2. Alice approves an unrestricted third party for her shares.
3. Alice's own `withdraw` reverts with `ActionRestricted`.
4. The third party calls `withdraw(assets, alice, alice)` — only `caller` is checked — burns Alice's shares and returns iUSD to Alice. Restriction bypassed.

## Vulnerable code

```solidity
function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
    internal
{
    _checkActionRestriction(caller); // @> VULN: owner never validated
    return ERC4626._withdraw(caller, receiver, owner, assets, shares);
}

function _update(address _from, address _to, uint256 _value) internal override {
    if (_from != address(0) && _to != address(0)) {
        _checkActionRestriction(_from);
    }
    // burns skip the _from check
    return ERC20._update(_from, _to, _value);
}
```

**Fix:** also call `_checkActionRestriction(owner)` in `_withdraw`.

## Diagrams

```mermaid
sequenceDiagram
  participant Alice
  participant Any as Unrestricted spender
  participant ST as StakedToken
  participant Asset as iUSD
  Note over Alice: restrictedUntil = far future
  Alice->>ST: approve(Any, 1000e18)
  Alice->>ST: withdraw as self
  ST-->>Alice: revert ActionRestricted
  Any->>ST: withdraw(1000e18, Alice, Alice)
  ST->>ST: check only caller=Any OK
  ST->>ST: burn Alice shares
  ST->>Asset: transfer Alice 1000e18
  Note over Alice: restriction bypassed
```

## Impact

Restricted stakers can still exit (or be exited) via any approved spender, defeating transfer/withdraw locks used for cooldowns, sanctions, or exit controls.

## Sources

- [AuditVault #55053](https://github.com/Auditware/AuditVault/blob/main/findings/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.md)
- [Spearbit InfiniFi March 2025](https://github.com/spearbit/portfolio/blob/master/pdfs/InfiniFi-Spearbit-Security-Review-March-2025.pdf)
- Reduced `StakedToken._withdraw` / `_update` from the finding (fixed in `913960a9`)

## Fix

**Also reject a withdraw whose share owner is action-restricted.** `_withdraw` now calls `_checkActionRestriction` on `owner` as well as `caller`. Storage layout and the external interface stay the same. This is the owner check infiniFi shipped in [913960a9](https://github.com/InfiniFi-Labs/infinifi-contracts/commit/913960a9ae2897fa82fe5ca04a6ba85370956d28), which Spearbit verified.

```diff
-    /// @dev Vulnerable _withdraw (StakedToken.sol#L139): only checks caller.
+    /// @dev _withdraw checks the caller and the share owner (StakedToken.sol#L139).
     function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
         internal
     {
-        _checkActionRestriction(caller); // @> VULN: owner (and receiver) never validated
-        // FIX: _checkActionRestriction(owner);
+        _checkActionRestriction(caller);
+        _checkActionRestriction(owner);
         if (caller != owner) {
```

**Why it stops the exploit.** `anyAddress.withdraw(1000e18, alice, alice)` still passes the caller check, because the spender is not restricted. `_checkActionRestriction(owner)` then reverts `ActionRestricted` for Alice, before the allowance is spent, the shares are burned, or iUSD moves. Stopped at that call, Alice still holds 1000e18 shares, her iUSD balance is 0, and the vault still holds 1000e18. `Exploit.run()` reverts with the same error, so the recorded run pays out nothing.

**Provenance.** Spearbit's recommendation was to validate the owner argument in `_withdraw`. infiniFi recorded the fix as commit `913960a9` and Spearbit verified it ([Cantina report, finding 5.1.5](https://cantina.xyz/portfolio/d6c09146-05b0-4784-943e-17171b921edd)). That repository is no longer public, so the patch is the verified owner check on this reduced `StakedToken`, not a later redesign. `_update` still skips the restriction on a burn; the only burn here is the one `_withdraw` performs after the new check. The public [infinifi-protocol](https://github.com/InfiniFi-Labs/infinifi-protocol) tree removes `ActionRestriction` from `StakedToken` and puts transfer locks on `LockedPositionToken._update`, which checks `_from` even on a burn.

**Verified with Foundry.** The patched contracts are [patch/src/test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.sol](patch/src/test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving.sol). [test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving_patch.sol](test/55053-stakedtoken-holders-can-circumvent-restriction-by-approving_patch.sol) runs the same `Exploit` against them. From this folder:

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the approved withdraw pays Alice 1000e18 iUSD; her direct withdraw reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the approved withdraw reverts `ActionRestricted`; Alice keeps 1000e18 shares and 0 iUSD, and the vault keeps 1000e18. `Exploit.run()` reverts the same way and records no payout |
| `test_patched_allowanceWithdrawStillWorks` (honest exit) | PASS: an approved spender withdraws 400e18 and the holder withdraws the remaining 600e18, so the holder ends with 1000e18 iUSD. A restriction timestamp that has already passed still allows a 100e18 exit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `StakedToken`. "Go to the fix" stops on `_checkActionRestriction(owner)`, which reverts `ActionRestricted`.
