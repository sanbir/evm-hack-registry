# PoolTogether: a 1-wei deposit plus an aToken donation gives the next depositor 0 shares

> **Vulnerability classes:** vuln/arithmetic/precision-loss

> **Reproduction:** local synthetic, no fork. `_tokenToShares` keeps the audited formula. The second depositor's 9,999 underlying mints 0 shares and the attacker keeps it. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault.md -->
<!-- date: 2022-04 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the second depositor receives 0 shares and loses 9,999 underlying |
| **Protocol** | PoolTogether — `AaveV3YieldSource._tokenToShares` |
| **Vulnerable code** | `tokens * totalSupply / aToken.balanceOf(this)` with no virtual offset |
| **Bug class** | First-depositor inflation |
| **Finding** | Code4rena 2022-04 PoolTogether · #24991 · WatchPug, unforgiven |
| **Report** | [code4rena.com/reports/2022-04-pooltogether](https://code4rena.com/reports/2022-04-pooltogether) |

## Root cause

When `totalSupply` is not zero, shares are:

```solidity
return _tokens.mul(_supply).div(aToken.balanceOf(address(this)));
```

There is no virtual offset. The first depositor supplies 1 wei and receives 1 share. They then transfer 10,000 aTokens directly to the yield source. That donation increases `aToken.balanceOf(vault)` without minting shares, so one share now claims about 10,000 underlying.

The next depositor supplies 9,999 underlying:

```text
shares = 9_999e18 * 1 / (10_000e18 + 1) = 0
```

The vault still pulls the underlying and supplies it to Aave. The depositor's share balance stays 0. The attacker redeems the only share, receives the whole aToken balance, and keeps the 9,999.

## Attack path

```mermaid
flowchart TD
    A["Attacker deposits 1 wei and receives 1 share"] --> B["Attacker donates 10,000 aTokens to the vault"]
    B --> C["Second depositor sends 9,999 underlying"]
    C --> D["Share formula divides by the inflated aToken balance"]
    D --> E["9,999e18 times 1 share over 10,000e18 rounds to 0"]
    E --> F["Vault still pulls the 9,999 and mints nothing"]
    F --> G["Attacker redeems the only share and keeps the 9,999"]
```

## PoC

```bash
cd 24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault_exp
forge test -vv
```

The exploit asserts `victimShares == 0` and the attacker balance is `9_999 ether`. The control vault adds a virtual offset of `1_000_000` on the same formula. The same second deposit then mints a non-zero share balance (greater than 100,000).

## Remediation

Mint shares against a virtual offset so a 1-wei donation cannot dominate the rate, and reject a zero share mint:

```solidity
return _tokens.mul(_supply + OFFSET).div(aToken.balanceOf(address(this)) + OFFSET);
```

PoolTogether fixed this in [pooltogether/aave-v3-yield-source#15](https://github.com/pooltogether/aave-v3-yield-source/pull/15).

## Fix

**Reject a zero-share mint and price shares in token units.** On the path `Exploit` deploys (`useOffset = false`), shares are `tokens * 1e18 / pricePerShare`, with `pricePerShare = 1e18 * aToken balance / totalSupply`. `supplyTokenTo` and `redeemToken` revert with `AaveV3YS/shares-gt-zero` when that result is 0. The constructor, the storage layout, and the `useOffset` branch are unchanged. This is the fix PoolTogether shipped ([aave-v3-yield-source#15](https://github.com/pooltogether/aave-v3-yield-source/pull/15)).

```diff
     uint256 internal constant OFFSET = 1_000_000;
+    // 10**decimals of this synthetic underlying (always 18).
+    uint256 internal constant TOKEN_UNIT = 1e18;

         if (useOffset) {
             return _tokens.mul(_supply + OFFSET).div(aToken.balanceOf(address(this)) + OFFSET);
         }
-        // @> VULN: donated aTokens inflate the denominator, so the next deposit rounds to 0 shares
-        return _tokens.mul(_supply).div(aToken.balanceOf(address(this)));
+        // PoolTogether PR 15: truncate pricePerShare in token units, then convert.
+        if (_tokens == 0) return 0;
+        return _tokens.mul(TOKEN_UNIT).div(_pricePerShare());

     function _sharesToToken(uint256 _shares) public view returns (uint256) {
         uint256 _supply = totalSupply();
         // tokens = (shares * yieldSourceATokenTotalSupply) / totalShares
-        return _supply == 0 ? _shares : _shares.mul(aToken.balanceOf(address(this))).div(_supply);
+        if (_supply == 0 || useOffset) {
+            return _supply == 0 ? _shares : _shares.mul(aToken.balanceOf(address(this))).div(_supply);
+        }
+        if (_shares == 0) return 0;
+        return _shares.mul(_pricePerShare()).div(TOKEN_UNIT);
     }

+    /// @notice pricePerShare = tokenUnit * aToken balance / totalSupply (PR 15).
+    function _pricePerShare() internal view returns (uint256) {
+        uint256 _supply = totalSupply();
+        return _supply == 0 ? TOKEN_UNIT : TOKEN_UNIT.mul(aToken.balanceOf(address(this))).div(_supply);
+    }

     function supplyTokenTo(uint256 _depositAmount, address _to) external {
         uint256 _shares = _tokenToShares(_depositAmount);
+        require(_shares > 0, "AaveV3YS/shares-gt-zero");
         underlying.transferFrom(msg.sender, address(this), _depositAmount);

     function redeemToken(uint256 _redeemAmount) external returns (uint256) {
         uint256 _shares = _tokenToShares(_redeemAmount);
+        require(_shares > 0, "AaveV3YS/shares-gt-zero");
         _burn(msg.sender, _shares);
```

**Why it stops the exploit.** The 1 wei deposit still mints 1 share, and the 10,000 aToken donation still increases the vault balance. `supplyTokenTo(9_999e18)` then gets 0 shares. The new `require` reverts with `AaveV3YS/shares-gt-zero` before `transferFrom`, so the depositor keeps 9,999e18 and the pool's underlying stays 10,000e18 + 1 wei. Redeeming 9,999e18 reverts the same way. `Exploit.run()` reverts, so the recorded profit is 0.

**Provenance.** The patch follows PoolTogether PR 15, commit [88e46c5](https://github.com/pooltogether/aave-v3-yield-source/commit/88e46c513921df7218f3b143ea3d01777070c68e): `_pricePerShare` scaled by `10**decimals`, and `require(_shares > 0, "AaveV3YS/shares-gt-zero")` on supply and redeem. That contract stores the unit in an immutable set in the constructor. This underlying is fixed at 18 decimals, and `Exploit` still calls `new AaveV3YieldSource(underlying, aToken, pool, false)`, so `TOKEN_UNIT` is the constant `1e18`. The Remediation section above shows a virtual offset and attributes that formula to PR 15. PR 15 does not add an offset. With a 1 wei share and a 10,000e18 aToken donation, the new rate still rounds 9,999e18 down to 0 shares; the require is what stops the pull. The `useOffset` formula already in this file is the PoC's control and is left unchanged.

**Verified with Foundry.** The patched contracts are [patch/src/test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault.sol](patch/src/test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault.sol). [test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault_patch.sol](test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault_patch.sol) runs the same `Exploit` against them.

```bash
cd 24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_depositor_gets_zero_shares` (control, original code) | PASS: victim shares 0, attacker profit 9,999e18 |
| `test_control_virtual_offset_mints_shares` (original offset control) | PASS: the same second deposit mints more than 100,000 shares |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `AaveV3YS/shares-gt-zero`; victim underlying stays 9,999e18; pool underlying stays 10,000e18 + 1 wei; attacker shares stay 1 |
| `test_patched_depositAndRedeem` (honest supply and redeem) | PASS: 1,000e18 and 500e18 mint 1:1; redeeming 400e18 returns 400e18; the other 500e18 shares still convert to 500e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `require(_shares > 0)` that reverts the 9,999 deposit.

## References

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault.md
- Report: https://code4rena.com/reports/2022-04-pooltogether
- `_tokenToShares`: https://github.com/pooltogether/aave-v3-yield-source/blob/e63d1b0e396a5bce89f093630c282ca1c6627e44/contracts/AaveV3YieldSource.sol#L352-L366
