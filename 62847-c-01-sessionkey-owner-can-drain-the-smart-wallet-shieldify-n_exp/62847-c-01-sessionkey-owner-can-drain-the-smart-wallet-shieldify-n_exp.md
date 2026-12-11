# Etherspot: a session key approves itself and drains the wallet

> **Vulnerability classes:** `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.md -->
<!-- date: 2025-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The session key takes 1,000 USDC that was not in its lock, plus the wallet's USDT, WETH, and WBTC. The wallet ends at 0 |
| **Vulnerable contract** | `CredibleAccountModule._validateSingleCall` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the session key owner) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-10 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | `approve` returns true for any spender and any amount |

## TL;DR

A session is locked to 100 USDT and 1 WETH. `_validateSingleCall` returns true for every ERC-20 `approve` and never reads the spender or the amount. The session key makes the wallet approve itself for `type(uint256).max` on USDC, USDT, WETH, and WBTC, then `transferFrom`s each balance. USDC was not in the lock. The session key receives 1,000 USDC. The wallet's four token balances are 0.

## The vulnerable code

```solidity
bytes4 selector = bytes4(_callData);
if (selector == APPROVE) return true; // @> VULN: approve of any spender and any amount is allowed
```

```diff
- if (selector == APPROVE) return true;
+ if (selector == APPROVE) {
+     (address spender, uint256 amount) = abi.decode(_callData[4:], (address, uint256));
+     require(spender == address(this), "spender");
+     require(amount <= lockedAmount[target], "lock");
+     return true;
+ }
```

## Root cause

The module treats the approve selector as sufficient authorization. The session lock is stored and never consulted. The spender in the calldata can be the session key itself.

## Preconditions

- The wallet has enabled this session key.
- The lock records 100 USDT and 1 WETH. It does not record USDC or WBTC.
- The wallet holds 1,000 USDC, 100 USDT, 5 WETH, and 2 WBTC.

## Attack walkthrough

1. The wallet is funded. USDC is outside the lock.
2. The session key asks the wallet to approve USDC to itself.
3. The module returns true on the approve selector.
4. `transferFrom` pulls 1,000 USDC.
5. The same approve is used for WBTC, and for the locked tokens, with no amount check.
6. The session key holds the 1,000 USDC. Every wallet balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Session lock is 100 USDT and 1 WETH"] --> B["Wallet also holds 1000 USDC, WETH, and WBTC"]
    B --> C["Session key submits approve to itself"]
    C --> D["VULN selector check returns true"]
    D --> E["transferFrom pulls USDC, USDT, WETH, and WBTC"]
    E --> F["Session key holds 1000 USDC. Wallet balances are 0"]
```

## Impact

The wallet owner loses 1,000 USDC that the session was never allowed to touch, and also loses the locked USDT and WETH plus the extra WBTC. Checking that the spender is the module, and that the amount is inside the lock, stops the approval.

## Fix

**Accept a session key's approve only when the spender is the module.** `_validateSingleCall`
no longer returns true for every ERC-20 `approve`: it hands the calldata to a new
`_validateApproveCall`, which requires the standard 68-byte `approve(address,uint256)` calldata and a
spender equal to the `CredibleAccountModule` itself. This is the fix Etherspot shipped
([commit c82e4a1](https://github.com/etherspot/etherspot-modular-accounts/commit/c82e4a1a6ae093492ffc96793a0b06040f2480a5)).
No storage, interface or other contract changes.

```diff
     function _validateSingleCall(address target, bytes calldata _callData) internal view returns (bool) {
         bytes4 selector = bytes4(_callData);
-        if (selector == APPROVE) return true; // @> VULN: approve of any spender and any amount is allowed
-        // FIX: (address spender, uint256 amount) = abi.decode(_callData[4:], (address, uint256)); require(spender == address(this));
+        if (selector == APPROVE) return _validateApproveCall(_callData); // FIX: the spender must be this module
         if (target != address(this)) return false;
         return true;
     }
+
+    /// FIX (Etherspot commit c82e4a1): an approve is valid only if it names this module as the spender.
+    function _validateApproveCall(bytes calldata callData) internal view returns (bool) {
+        if (callData.length != 68) return false;
+        (address spender,) = abi.decode(callData[4:], (address, uint256));
+        return spender == address(this);
+    }
```

**Why it stops the exploit.** The attack's first step is `approve(sessionKey, type(uint256).max)` on
USDC, sent through `Wallet.execute`. The spender is the session key, not the module, so
`_validateApproveCall` returns false, `validate()` returns false and `execute` reverts with
`session`. The revert rolls back the whole `run()`: no allowance is granted, no `transferFrom`
runs, and the session key ends with 0 USDC instead of 1,000. An approve that names the module
as spender still goes through.

**Provenance.** Shieldify recommended checking that the approve's spender is the
`CredibleAccountModule` in both `_validateSingleCall` and `_validateBatchCall`. Etherspot's
audit-fix commit c82e4a1 added `_validateApproveCall` (68-byte length check plus
`spender == address(this)`) to both paths; commit
[240eef0](https://github.com/etherspot/etherspot-modular-accounts/commit/240eef0865006dddafb6fcacd8f0191e5df5601a) dropped its unused
`target` argument, which is the form used here. This PoC's module only has the single-call path.
The unused `amount` is left unnamed to avoid a compiler warning. Etherspot did not add the
amount check that the diff under "The vulnerable code" sketches (`amount <= lockedAmount`): the
real module enforces locked amounts when it pulls tokens in `claim()`, so only the spender check
was shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.sol](patch/src/test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.sol);
[test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n_patch.sol](test/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_session_key_drains_unlocked_usdc` (control, original code) | PASS: the session key takes 1,000 USDC; wallet USDC, USDT, WETH and WBTC all 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `session`; session key holds 0 USDC, no allowance; an approve-to-self against a wallet holding 1,000 USDC is rejected and the wallet keeps it |
| `test_patched_sessionCanStillApproveModule` (functionality) | PASS: a session key approves the module for 100 USDT; approve-to-self, unknown keys, non-68-byte approves and non-module targets are rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the spender check that rejects the
session key's approve.

## How to reproduce

```bash
cd 62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62847-c-01-sessionkey-owner-can-drain-the-smart-wallet-shieldify-n.md
- Shieldify Etherspot review: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md
- `_validateSingleCall`: https://github.com/etherspot/etherspot-modular-accounts/blob/9019f2a78c36e74bdb1df4029672998cb4631162/src/modules/validators/CredibleAccountModule.sol#L763
