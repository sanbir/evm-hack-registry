# Blueberry HyperEvmVault: redeem preview converts on the caller, not the share owner

> **Vulnerability classes:** vuln/theft · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the overridden `previewWithdraw` / `previewRedeem` bodies are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-03-26.md -->

## Root cause

Withdrawals in HyperEvmVault are gated by a per-account `redeemRequests` snapshot (the shares and assets that settled back from L1). The overridden `previewWithdraw()` / `previewRedeem()` index that snapshot by `msg.sender` — the **caller** — even though ERC4626 supports a flow where the caller differs from the share `owner`. The vulnerable bodies, reproduced verbatim from the report:

```solidity
function previewWithdraw(uint256 assets_) public view override(ERC4626Upgradeable, IERC4626) returns (uint256) {
    V1Storage storage $ = _getV1Storage();
@>  RedeemRequest memory request = $.redeemRequests[msg.sender];
    return assets_.mulDivUp(request.shares, request.assets);
}

function previewRedeem(uint256 shares_) public view override(ERC4626Upgradeable, IERC4626) returns (uint256) {
    V1Storage storage $ = _getV1Storage();
@>  RedeemRequest memory request = $.redeemRequests[msg.sender];
    return shares_.mulDivDown(request.assets, request.shares);
}
```

`_withdraw()` correctly burns the **owner's** shares and spends the **owner's** allowance, but the payout amount it transfers is computed by these previews off the **caller's** request. So a caller with a more favourable snapshot redeems the owner's shares at the caller's conversion rate.

## Why it's exploitable here

With numbers taken from the reproduction:

1. Honest depositors seed the pool with `1000e18`.
2. The victim `owner` deposits `100e18` (mints `100e18` shares) and legitimately requests a redeem at the 1:1 L1 rate, so `redeemRequests[owner] = {shares: 100e18, assets: 100e18}` — worth exactly `100e18`.
3. The attacker deposits `100e18`, sets the L1 settlement rate to 3x, and records its own request, so `redeemRequests[attacker] = {shares: 100e18, assets: 300e18}`.
4. The owner approves the attacker as a shares spender (`100e18`) — the standard ERC4626 caller-differs-from-owner flow.
5. The attacker calls `redeem(100e18, attacker, owner)`. `previewRedeem` reads `redeemRequests[msg.sender]` = the attacker's request, computing `100e18.mulDivDown(300e18, 100e18) = 300e18`. `_withdraw` burns the owner's `100e18` shares but transfers `300e18` to the attacker — 3x the owner's fair value.

Net result: the attacker extracts `300e18` for a position worth `100e18`, a `200e18` theft that drains honest depositors' pooled liquidity.

## Attack path

```mermaid
flowchart TD
  S0["Underlying vault asset token"]
  S1["Owner approves the spender"]
  S2["Deposit shares at 1:1"]
  S3["Withdraw transfers preview amount"]
  S4["Attacker sets favorable redeem rate"]
  H["Owner's shares redeem at caller's 3x rate — pool drained 300e18"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a…`:

1. **L50** — Underlying vault asset token: Setup: declares the vault's underlying ERC20, the pooled asset honest depositors fund and that the exploit ultimately drains.
2. **L117** — Owner approves the spender: Setup: the shares' `approve()` grants a spender an allowance, enabling the ERC4626 flow where the redeeming caller differs from the share owner.
3. **L137** — Deposit shares at 1:1: Setup: depositors mint vault shares 1:1 for assets; honest users and the victim owner both fund the pool here before requesting any redeem.
4. **L164** — Withdraw transfers preview amount: The `_withdraw` core burns the owner's shares but transfers the `assets` amount the preview computed — the value the flawed preview inflates.
5. **L207** — Attacker sets favorable redeem rate: Setup: writes the per-account L1 settlement rate; the attacker snapshots its own request at 3x while the owner's stayed at 1x.
6. **L222** — previewWithdraw indexes the caller: `previewWithdraw` reads `redeemRequests[msg.sender]` (the caller) — the withdraw-path twin of the same bug, converting on the caller, not the owner.
7. **L228** — previewRedeem uses caller not owner: Root cause: `previewRedeem` reads `redeemRequests[msg.sender]` (the caller), so the owner's shares redeem at the caller's 3x rate — paying triple and draining the pool.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **the attacker redeems the owner's `100e18`-worth shares for `300e18`, a `200e18` theft that drains the pooled liquidity of honest depositors**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Allow withdraw and redeem only when the caller is the share owner.** `HyperEvmVault` now overrides `_withdraw` and requires `caller == owner`, reverting `OnlyOwnerCanWithdraw` otherwise. Storage layout is unchanged. The ABI of `withdraw` / `redeem` is unchanged; those calls now revert when the caller is not the share owner. `previewWithdraw` and `previewRedeem` still read `redeemRequests[msg.sender]`, as in the shipped vault: once only the owner can withdraw, that caller is the owner. This is the fix Blueberry shipped ([PR #23](https://github.com/Blueberryfi/blueberry-v2-contracts/pull/23), [commit 032f7cd](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/032f7cd6dc27f159697b84d962af3b18ccb33dd2)).

```diff
     function redeemRequestOf(address user) external view returns (uint256 shares_, uint256 assets_) {
         RedeemRequest memory r = _v1.redeemRequests[user];
         return (r.shares, r.assets);
     }
+
+    /// @notice Protocol fix (Blueberry PR #23): only the share owner may withdraw or redeem.
+    ///         previewWithdraw/previewRedeem still key redeemRequests by msg.sender; with
+    ///         caller == owner that is the share owner, so conversion uses the owner's snapshot.
+    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
+        internal
+        override
+    {
+        require(caller == owner, "OnlyOwnerCanWithdraw");
+        super._withdraw(caller, receiver, owner, assets, shares);
+    }
 }
```

**Why it stops the exploit.** The attack needs `redeem(100e18, attacker, owner)` so `_withdraw` burns the owner's shares while `previewRedeem` converts on the attacker's 3x request and pays `300e18`. With the fix, `redeem` still computes that preview, then `_withdraw` sees `caller != owner` and reverts `OnlyOwnerCanWithdraw`. The whole `run()` rolls back: the attacker receives `0`, the vault pays out `0`, and the `200e18` theft does not happen. The share owner can still redeem their own request and receive the `100e18` that request recorded.

**Provenance.** Pashov's recommendation was to override `withdraw()` and `redeem()` so conversion uses `$.redeemRequests[owner]`. Blueberry instead merged PR #23: `_withdraw` requires `caller == owner` (`OnlyOwnerCanWithdraw`). The patch applies that shipped check. The reduction uses the string `"OnlyOwnerCanWithdraw"` rather than the protocol's custom error, matching this file's other `require` strings.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share.sol](patch/src/test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share.sol); [test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share_patch.sol](test/61469-h-01-flawed-withdrawal-logic-when-caller-differs-from-share_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_callerRequestConversion_drainsPool` (control, original code) | PASS: attacker paid `300e18` for a request worth `100e18`; net theft `200e18` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `OnlyOwnerCanWithdraw`; attacker balance `0`, vault payout `0` |
| `test_patched_ownerRedeemPaysOwnRequest` (functionality) | PASS: spender redeem reverts and the vault keeps both `100e18` deposits; the owner then redeems and receives `100e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the `caller == owner` check in `_withdraw`, which reverts `OnlyOwnerCanWithdraw`.
