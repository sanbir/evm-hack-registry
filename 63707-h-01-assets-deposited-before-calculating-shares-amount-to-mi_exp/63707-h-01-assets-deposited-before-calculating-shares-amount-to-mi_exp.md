# Hybra Finance — Assets deposited before calculating shares to mint

> **Vulnerability classes:** vuln/logic/wrong-order · first-deposit · indirect-loss

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi_exp.sol](test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** `severity/high` · `sector/governance` · `platform/code4rena` · `wrong-order` · `first-deposit` · `fot-slippage` · `indirect-loss`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — depositors mint fewer gHYBR shares than fair, permanent asset loss |
| **Protocol** | Hybra Finance (GovernanceHYBR) |
| **Vulnerable code** | `GovernanceHYBR.deposit` — `calculateShares` after `deposit_for` |
| **Bug class** | Wrong order: assets updated before share mint math |
| **Finding** | Code4rena 2025-10-hybra-finance · #63707 · reporter **testnate** |
| **Report** | [Code4rena Hybra Finance](https://code4rena.com/reports/2025-10-hybra-finance) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.md) |
| **Status** | Audit finding — mitigated in project follow-up. Reproduced as a reduced local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `deposit` first moves HYBR into the voting escrow (increasing `totalAssets`).
2. Then `shares = calculateShares(amount)` uses the **post**-deposit total.
3. At 1:1 with 100 already deposited, a second 100 HYBR mints only 50 shares.
4. The depositor permanently under-owns the vault relative to a fair pre-deposit ratio.

---

## The vulnerable code

```solidity
// Add to existing veNFT
IERC20(HYBR).approve(votingEscrow, amount);
IVotingEscrow(votingEscrow).deposit_for(veTokenId, amount);

// FIX: calculate shares BEFORE deposit_for
uint256 shares = calculateShares(amount); // @> VULN: after totalAssets increased
_mint(recipient, shares);
```

---

## Root cause

Share mint uses a denominator that already includes the caller's own assets, so those assets are treated as if they were prior rewards.

## Preconditions

- `veTokenId` already initialized (or first deposit path still works; bug bites subsequent deposits).
- Non-zero `totalSupply` / `totalAssets` before the victim deposit.

## Attack walkthrough

1. Bob deposits 100 HYBR → 100 gHYBR at 1:1.
2. Alice deposits 100 HYBR.
3. Escrow total becomes 200 before share calc.
4. Alice receives `100 * 100 / 200 = 50` shares instead of 100.

## Diagrams

```mermaid
flowchart TD
    A["Bob deposits 100 HYBR"] --> B["100 gHYBR minted 1:1"]
    B --> C["Alice deposits 100 HYBR"]
    C --> D["deposit_for increases totalAssets to 200"]
    D --> E["VULN: calculateShares with inflated total"]
    E --> F["Alice mints only 50 shares"]
    F --> G["Permanent under-ownership"]
```

---

## Impact

Every subsequent depositor suffers self-slippage proportional to their deposit size relative to existing TVL. Large deposits lose the most share value.

## Fix

**Calculate the shares to mint before the deposit reaches the voting escrow.** `deposit` now calls
`calculateShares(amount)` right after pulling the HYBR in, before `create_lock` / `deposit_for`
add it to `totalAssets`; the old call after the if/else becomes a comment. Nothing else changes:
the storage layout, the interface and `calculateShares` itself are as before.

```diff
     function deposit(uint256 amount, address recipient) external {
         require(amount > 0, "amt");
         HYBR.transferFrom(msg.sender, address(this), amount);
-
+        uint256 shares = calculateShares(amount); // FIX: priced at the ratio before this deposit reaches the escrow
         if (veTokenId == 0) {
             HYBR.approve(address(votingEscrow), amount);
             veTokenId = votingEscrow.create_lock(amount, 0);
         } else {
             // Add to existing veNFT
             HYBR.approve(address(votingEscrow), amount);
             votingEscrow.deposit_for(veTokenId, amount);
             // Extend lock omitted
         }
 
         // FIX: calculate shares BEFORE deposit_for / create_lock so totalAssets excludes this deposit
-        uint256 shares = calculateShares(amount); // @> VULN: shares calculated AFTER deposit increased totalAssets
+        // (moved: shares are now calculated before deposit_for / create_lock, above)
 
         // Mint gHYBR shares
         _mint(recipient, shares);
     }
```

**Why it stops the exploit.** Alice's shares are now quoted while `totalSupply` and `totalAssets`
are both 100e18 (Bob's deposit only): `100e18 * 100e18 / 100e18 = 100e18` gHYBR, the same 1:1
Bob got, instead of 50e18 against the post-deposit 200e18. The run requires Alice to end up with
fewer shares than Bob, so `require(aliceShares < bobShares)` reverts with `alice under-minted` and
the run is rolled back. Replaying the same two deposits on the patched vault, Alice holds 100e18
of 200e18 shares and her claim is exactly her 100 HYBR.

**Provenance.** The Code4rena report's recommended mitigation for H-01: move
`uint256 shares = calculateShares(amount);` above the veNFT deposit. Hybra mitigated the finding in
ve33 PR 4, described as "calculating shares use the pool ratio at the time of deposit", and the
[mitigation review](https://code4rena.com/reports/2025-10-hybra-finance) confirmed it. That
repository is private, so the shipped code could not be read; the patch applies the recommendation
to the PoC's reduced `GovernanceHYBR`. The same PR also added a zero-share check for a separate
finding, which is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.sol](patch/src/test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.sol);
[test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi_patch.sol](test/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_alice_mints_fewer_shares_due_to_deposit_before_calc` (control, original code) | PASS: Bob 100e18 shares, Alice 50e18 for the same 100 HYBR |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `alice under-minted`; replaying both deposits gives Bob and Alice 100e18 shares each, Alice's claim 100e18 HYBR |
| `test_patched_depositPricesAtPreDepositRatio` (functionality) | PASS: after 100 HYBR of compounded rewards (price 2), a 100 HYBR deposit mints 50e18 shares; claims are 100e18 for the new depositor and 200e18 for the first |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the share calculation that now runs
before Alice's HYBR is deposited into the escrow.

## Sources

- [AuditVault finding #63707](https://github.com/Auditware/AuditVault/blob/main/findings/63707-h-01-assets-deposited-before-calculating-shares-amount-to-mi.md)
- [Code4rena 2025-10-hybra-finance report](https://code4rena.com/reports/2025-10-hybra-finance)
- [code-423n4/2025-10-hybra-finance @ 66c42f3 GovernanceHYBR.sol](https://github.com/code-423n4/2025-10-hybra-finance/blob/66c42f3c9754f1b38942c69ebc0d3e4c0f8fdeb2/ve33/contracts/GovernanceHYBR.sol)
