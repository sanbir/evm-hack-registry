# Valantis surplus is spent as the caller's swap payment

> **Vulnerability classes:** vuln/reentrancy/callback-payment · vuln/defi/surplus-theft

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy.md -->
<!-- date: 2025-03 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The caller receives 100 stHYPE. The 100 of token1 that pays for it comes from the module's surplus, not from the caller |
| **Vulnerable contract** | `Pool.swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` with value 100, forwarded to the module |
| **Chain / block / date** | Ethereum model · block 0 · 2025-03 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `update` transfers surplus token1 into the pool during a swap callback, and the pool counts that balance increase as payment |

```mermaid
flowchart TD
    A["The module holds 100 of surplus and the pool holds 100 token0"] --> B["swap is called with the callback flag and no token1"]
    B --> C["The callback calls update"]
    C --> D["update wraps the 100 and transfers it to the pool"]
    D --> E["VULN the pool measures a balance increase of 100"]
    E --> F["The caller receives 100 token0"]
    B --> G["Control reverts update while the pool is inside swap"]
    G --> H["A normal swap pays its own 100 and the surplus stays"]
```

## TL;DR

`update` wraps a native surplus and `safeTransfer`s the wrapped token straight to the pool. A swap that sets `isSwapCallback` measures `token.balanceOf(pool)` after the callback and treats any increase as the caller's payment.

The module holds 100. The pool holds 100 token0. The caller has no token1. During the callback, `update` moves the 100 into the pool. The pool records a payment of 100 and sends 100 token0 to the caller.

The fixed `update` reverts while `pool.inSwap()` is true, so the callback cannot spend the surplus. A swap with the callback flag off pulls 100 of the caller's own token1, and the module still holds its 100.

## The vulnerable code

```solidity
uint256 got = token1.balanceOf(address(this)) - pre;
received = got; // @> VULN: token1 sent by update() during the callback counts as the caller's payment
require(got >= amountOut, "unpaid");
```

`update` is the quoted donor:

```solidity
token1.deposit{value: surplus}();
token1.transfer(address(pool), surplus);
```

## Impact

The module's 100 surplus pays for the caller's swap. The caller holds 100 stHYPE and spent none of their own token1.

## Fix

**Refuse update() while the pool is inside a swap.** `Module.update()` now reverts when `pool.inSwap()` is true. Storage layout, the `update` interface, and `Pool.swap`'s balance-delta payment check are unchanged. This is the check Valantis shipped on `stHYPEWithdrawalModule.update` ([`whenPoolNotLocked`](https://github.com/ValantisLabs/valantis-stex/blob/main/src/withdrawal-modules/stHYPEWithdrawalModule.sol)): the pool lock is read through `isLocked()`, and `update` reverts `stHYPEWithdrawalModule__PoolNonReentrant` while that lock is held. This PoC already exposes the same lock as `pool.inSwap()`.

```diff
     function update() external {
+        require(!pool.inSwap(), "in swap"); // FIX: refuse to donate surplus while the pool is inside swap
         uint256 bal = address(this).balance;
         uint256 surplus = bal;
         surplusLeft = surplus;
```

**Why it stops the exploit.** The attack needs `update()` to wrap the module's 100 and transfer that token1 to the pool during the swap callback, so `swap` counts the balance increase as payment. With the fix, `update()` reverts `in swap` as soon as the callback calls it. The revert unwinds the callback and `swap`, the module keeps its 100, the pool keeps its 100 token0, and the caller receives 0 token0. `update()` outside a swap still donates the surplus, and a paid swap with the callback flag off still works.

**Provenance.** Hexens recommended a `donate` function on SovereignPool with `nonReentrant`, or dummy calls that detect a revert from the pool lock, because that lock was not exposed ([Hexens report, VLTS3-13](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2025-03-17-Valantis.md)). Valantis instead exposed `isLocked()` on the pool and added `whenPoolNotLocked` to `update()`. The patch applies that shipped check. `ModuleFixed`, the control contract already in the PoC, is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy.sol](patch/src/test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy.sol);
[test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_patch.sol](test/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_patch.sol)
runs the same `Exploit` against it.

```bash
cd 56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_surplus_pays_for_the_swap` (control, original code) | PASS: attacker holds 100 token0, paid 0 token1, module surplus is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `in swap`; the same callback path leaves the module with 100, the pool with 100 token0, and the caller with 0 token0 |
| `test_patched_updateDonatesSurplusOutsideSwap` (functionality) | PASS: `update()` outside a swap wraps 100 and sends 100 token1 to the pool |
| `test_patched_paidSwapStillWorks` (functionality) | PASS: a paid swap gives 100 token0 for 100 token1 and leaves the module surplus at 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the `in swap` check at the start of `update()`.

## How to reproduce

```bash
cd 56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy_exp
forge test -vv
```

`test_exploit_surplus_pays_for_the_swap` asserts the attacker holds 100 token0 and the module balance is 0. `test_control_swap_cannot_spend_the_surplus` asserts the callback reverts and a paid swap leaves the 100 surplus in the module.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56683-vlts3-13-direct-theft-of-surplus-balance-when-unstaking-sthy.md
- Hexens report: Valantis, 2025-03-17
