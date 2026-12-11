# Notional v4 — redeemNative reentrancy freezes yield tokens

> **Vulnerability classes:** single-function reentrancy · locked-funds · accounting desync

> **Reproduction:** reduced synthetic of AbstractYieldStrategy double-subtract path.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `severity/high` · `sector/lending` · `platform/mixbytes` · `single-function` · `locked-funds` · `reentrancy-guard`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — yield tokens frozen (balance > s_yieldTokenBalance); share price distortion |
| **Protocol** | Notional Finance v4 AbstractYieldStrategy |
| **Vulnerable code** | `_burnShares` subtracts full pre-reentrancy delta after reentrancy already moved N |
| **Bug class** | Reentrancy during redeem trade |
| **Finding** | MixBytes · Notional v4 · #63524 |

---

## TL;DR

`redeemNative` snapshots balance, swaps via a path including a malicious token that reenters `initiateWithdraw` (moves N yield tokens and decrements accounting). After return, burn subtracts (M+N) again → N tokens unaccounted/frozen.

## The vulnerable code

```solidity
s_yieldTokenBalance -= yieldTokensRedeemed; // @> VULN double-count after reentrancy
// FIX: nonReentrant on redeem/initiateWithdraw; restrict UniV2 path length
```

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Vault
    participant MalToken
    participant Router
    Attacker->>Vault: redeemNative
    Vault->>Vault: snapshot yieldTokensBefore
    Vault->>MalToken: swap path transfer
    MalToken->>Router: initiateWithdraw reenter
    Router->>Vault: processWithdraw N tokens
    Note over Vault: s_yieldTokenBalance minus N
    MalToken-->>Vault: return
    Vault->>Vault: subtract full M plus N again
    Note over Vault: N tokens frozen
```

## Impact

Permanent freeze of vault yield tokens; collateral health distortion and liquidation risk.

## Fix

**Guard the vault's withdraw entry with the same reentrancy lock as redeemNative.** `YieldVault`
gets one `nonReentrant` modifier, built on its existing (previously unused) `_inRedeem` bool, and
both `redeemNative()` and `processWithdrawRequest()` use it. `processWithdrawRequest()` is this
reduction's stand-in for the vault's `initiateWithdraw()`. No storage slot is added, no function
signature changes, and `_burnShares` itself is unchanged. This mirrors the fix Notional shipped
([notional-v4 PR #34, commit abcd6be](https://github.com/notional-finance/notional-v4/pull/34/commits/abcd6bef62b2c53cc8f680b92c8554a1a0474c4e)),
which adds `nonReentrant` to `AbstractYieldStrategy.initiateWithdraw()`.

```diff
     address public lendingRouter;
     address public tradeTarget; // malicious token used as "swap path"
     bool private _inRedeem;
-
+    modifier nonReentrant() { require(!_inRedeem, "REENTRANCY"); _inRedeem = true; _; _inRedeem = false; } // FIX: one lock shared by every vault entry point
     constructor(MockERC20 yt, MockERC20 a) {
     ...
     /// @dev Called by router during reentrancy — transfers N yield tokens + updates accounting.
-    function processWithdrawRequest(address to, uint256 n) external {
+    function processWithdrawRequest(address to, uint256 n) external nonReentrant { // FIX: withdraw entry is guarded too
         require(msg.sender == lendingRouter, "router");
         yieldToken.transfer(to, n);
         s_yieldTokenBalance -= n; // first subtraction of N
     }
 
     /// @notice Instant redeem with external trade (reentrancy surface).
-    function redeemNative(uint256 shares, address /*receiver*/) external {
+    function redeemNative(uint256 shares, address /*receiver*/) external nonReentrant {
         require(balanceOf[msg.sender] >= shares, "shares");
         _burnShares(msg.sender, shares);
     }
```

**Why it stops the exploit.** The double subtraction only happens if yield tokens leave the vault
*and* `s_yieldTokenBalance` is decremented while `_burnShares` is between its balance snapshot and
its own subtraction. With the fix, `redeemNative()` holds the lock across the whole trade, so when
the malicious path token re-enters through the router, `processWithdrawRequest()` reverts with
`REENTRANCY` before moving any tokens. The revert unwinds the trade and the redeem. In the PoC's
own run (20e18 seeded, 3e18 trade, 5e18 reentrant withdraw) nothing is frozen, where the original
code ends with 12e18 held against 7e18 accounted. Withdrawals and redeems outside each other still
work.

**Provenance.** Notional's commit abcd6be ("fix: adding more reentrancy guards") adds
`nonReentrant` to `initiateWithdraw()`, to the two liquidation hooks and to `collectFees()` (which
it also reorders); in the real contract `redeemNative()` already carried `nonReentrant`. Only the
`initiateWithdraw()` part has a counterpart in this reduction. The reduction's `redeemNative()`
had no guard, so it gets one too, which matches the real contract's state after the fix. MixBytes'
second recommendation, limiting Uniswap V2 paths to two tokens, is not in the three commits of
PR #34 and is not modelled here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system.sol](patch/src/test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system.sol);
[test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system_patch.sol](test/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: vault holds 12e18 yield tokens but accounts 7e18, so 5e18 are frozen |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `REENTRANCY`; nothing withdrawn, traded or frozen |
| `test_patched_reentrantRedeemCannotFreezeYield` (attack steps on a funded vault) | PASS: reentrant redeem reverts; balance, accounting and shares stay at 20e18 |
| `test_patched_redeemAndWithdrawStillWork` (vault still works) | PASS: honest redeem (20 → 17e18) and router withdraw (17 → 12e18) keep accounting equal to the balance |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the lock check that refuses the
reentrant withdraw.

## Sources

- [AuditVault #63524](https://github.com/Auditware/AuditVault/blob/main/findings/63524-redeemnative-reentrancy-enables-permanent-fund-freeze-system.md)
- [MixBytes Notional v4](https://github.com/mixbytes/audits_public/blob/master/Notional%20Finance/Notional%20v4/README.md)
- Fix: notional-finance/notional-v4#34
