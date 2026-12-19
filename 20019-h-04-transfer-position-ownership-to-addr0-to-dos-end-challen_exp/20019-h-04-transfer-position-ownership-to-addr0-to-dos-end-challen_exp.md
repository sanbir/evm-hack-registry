# Frankencoin — Transfer position ownership to address(0) DoSes end()

> **Vulnerability classes:** vuln/frozen-funds · vuln/ownership-transfer · vuln/dos-resistance

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.sol](test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — position owner sets `owner = address(0)`; `MintingHub.end` refunds excess bid to owner and reverts on ZCHF's zero-address guard, permanently locking the winning bid and the challenger's escrowed collateral |
| **Protocol** | [Frankencoin](https://frankencoin.com) |
| **Vulnerable code** | `MintingHub.end` → `zchf.transfer(owner, excess)` + ERC20 `_transfer` `require(recipient != address(0))`; enabler: unbounded `transferOwnership` |
| **Bug class** | Ownership transfer to zero → settlement DoS → frozen funds |
| **Finding** | Code4rena — Frankencoin, 2023-04 · #20019 · reporter **__141345__** |
| **Report** | [code4rena.com/reports/2023-04-frankencoin](https://code4rena.com/reports/2023-04-frankencoin) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.md) |
| **Status** | Audit finding — confirmed by Frankencoin |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Owner about to lose a challenge calls `transferOwnership(address(0))`.
2. Winning bid creates an excess refund path in `end()`.
3. `zchf.transfer(owner, excess)` reverts because recipient is zero.
4. Bid ZCHF and challenger collateral stay locked in the hub forever.

## The vulnerable code

```solidity
// MintingHub.end — excess refund
if (effectiveBid > fundsNeeded) {
    // @> VULN: reverts when owner is address(0)
    zchf.transfer(owner, effectiveBid - fundsNeeded);
}

// ERC20._transfer
function _transfer(address sender, address recipient, uint256 amount) internal virtual {
    require(recipient != address(0)); // zero-address guard
    ...
}
```

**Fix:** disallow `transferOwnership(address(0))`; optionally skip/burn excess when owner is zero.

## Root cause

Settlement always tries to refund excess bid to the current position owner. Ownership is transferable to the zero address, and the ZCHF ERC20 forbids transfers to zero — so a malicious (or desperate) owner can brick every `end()` that would pay them a refund.

## Attack walkthrough

1. Challenge + winning bid escrowed (period 0 so `end` is immediate).
2. Owner calls `transferOwnership(address(0))`.
3. Anyone calls `end()` → excess refund reverts.
4. Bid and challenger collateral remain in the hub; challenge never clears.

## Diagrams

```mermaid
flowchart TD
  A["Owner transferOwnership(address 0)"] --> B["Bidder escrow locked in hub"]
  B --> C["end tries zchf.transfer owner excess"]
  C --> D{"recipient == 0?"}
  D -->|"yes"| E["revert - end DoSed"]
  E --> F["Bid + challenger collateral frozen"]
```

## Impact

- Successful bidder loses the bid fund (locked, unrecoverable via `end`).
- Challenger loses escrowed collateral and challenge reward.
- Liquidation / challenge settlement for that position is permanently bricked when excess would be refunded.

## Taxonomy

- genome: frozen-funds, ownership-transfer, dos-resistance, reward-accounting
- sector: lending, token
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #20019](https://github.com/Auditware/AuditVault/blob/main/findings/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.md)
- [Code4rena report 2023-04-frankencoin](https://code4rena.com/reports/2023-04-frankencoin)
- Reduced from [code-423n4/2023-04-frankencoin](https://github.com/code-423n4/2023-04-frankencoin) `MintingHub.end` + `ERC20._transfer` + position ownership transfer

## Fix

**Reject position ownership transfers to the zero address.** `transferOwnership` now requires `newOwner != address(0x0)` before it writes `owner`. Nothing else changes: the storage layout and the external interface stay the same. This is the check Frankencoin shipped in `Ownable.setOwner` ([commit 4ee5e07](https://github.com/Frankencoin-ZCHF/Frankencoin/commit/4ee5e07ded87ebdd6ecbf9952d94f7614058191b)).

```diff
     function transferOwnership(address newOwner) external onlyOwner {
         // @> VULN (enabler): ownership may be set to address(0) — nothing forbids it.
         // FIX: require(newOwner != address(0)).
+        require(newOwner != address(0x0));
         owner = newOwner;
     }
```

**Why it stops the exploit.** After the 1060e18 ZCHF bid and the 1e18 of challenger collateral are escrowed, `run()` calls `transferOwnership(address(0))`. The new `require` fails with empty revert data, so the whole call rolls back. The bidder still holds 1060e18 ZCHF, the hub holds 0 ZCHF and 0 collateral, and `owner` is unchanged. `end()` never runs.

**Provenance.** Code4rena H-04 (finding 670) recommends disallowing a transfer of position ownership to `addr(0)`. Frankencoin confirmed and, on 2023-05-03, added `require(newOwner != address(0x0))` with no revert string inside `Ownable.setOwner`; `transferOwnership` calls `setOwner`. This synthetic `Position` does not inherit `Ownable`, so the same check is inlined into `transferOwnership`. The write-up's optional skip-or-burn of excess when the owner is zero was not what shipped. Ownership can no longer be zero, so `end()`'s refund path is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.sol](patch/src/test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen.sol). [test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen_patch.sol](test/20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen_patch.sol) runs the same `Exploit` against it. The control is the original PoC test.

```bash
cd 20019-h-04-transfer-position-ownership-to-addr0-to-dos-end-challen_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_transferToZero_dos_end_locks_funds` (control, original code) | PASS: `end()` reverts; hub keeps the 1060e18 ZCHF bid and 1e18 challenger collateral |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; bidder keeps 1060e18 ZCHF; hub ZCHF 0; hub collateral 0; owner unchanged |
| `test_patched_nonzeroTransferAndEndStillSettle` (functionality) | PASS: transfer to `address(0)` reverts; transfer to `0xBEEF` succeeds; `end()` refunds 7e18 excess, hub keeps 1053e18 ZCHF, bidder receives 1e18 collateral |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on `require(newOwner != address(0x0))`, which reverts the transfer.
