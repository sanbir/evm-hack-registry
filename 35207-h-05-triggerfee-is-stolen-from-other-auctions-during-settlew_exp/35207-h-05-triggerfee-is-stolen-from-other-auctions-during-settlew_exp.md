# Gondi — triggerFee stolen from other auctions in settleWithBuyout

> **Vulnerability classes:** vuln/fee-theft · vuln/single-function · vuln/reentrancy-guard

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.sol](test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `settleWithBuyout` pays `triggerFee` from the auction contract balance via `safeTransfer`, siphoning escrow belonging to other concurrent auctions; later auctions cannot settle |
| **Protocol** | [Gondi](https://www.gondi.xyz) — NFT multi-source lending / liquidation auctions |
| **Vulnerable code** | `settleWithBuyout`: `asset.safeTransfer(_auction.originator, fee)` instead of `safeTransferFrom(buyer, …)` |
| **Bug class** | Fee paid from shared contract balance rather than buyer funds |
| **Finding** | Code4rena — Gondi, 2024-04 · #35207 · reporter **minhquanym** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.md) |
| **Status** | Audit finding — confirmed; mitigated to `safeTransferFrom` buyer |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Multiple auctions share one contract balance of the principal asset.
2. Buyout correctly pulls other-lender repayment from the buyer.
3. `triggerFee` is paid with `safeTransfer` from the **contract**, not the buyer.
4. Fee is stolen from other auctions' escrow → shortfall / unsettled principal.

## The vulnerable code

```solidity
// @> VULN: fee from contract balance
uint256 fee = totalOwed.mulDivDown(_auction.triggerFee, _BPS);
asset.safeTransfer(_auction.originator, fee);
// FIX: asset.safeTransferFrom(msg.sender, _auction.originator, fee);
```

## Root cause

The buyout path never collects the trigger fee from the main lender. Paying it from the shared balance treats other auctions' locked funds as free liquidity for the fee.

## Attack walkthrough

1. Auction A escrows 1000 USDC in the house.
2. Auction B opens with 100 USDC escrow and 10% trigger fee.
3. Buyer settles B with buyout (repays B's other lenders from own wallet).
4. Originator B receives 10 USDC taken from the shared balance (A's funds).
5. Combined expected escrow short by exactly the fee.

## Diagrams

```mermaid
sequenceDiagram
  participant Buyer
  participant House as AuctionHouse
  participant Orig as OriginatorB
  Note over House: holds Auction A escrow 1000
  Buyer->>House: settleWithBuyout B
  Buyer->>House: repay B other lenders from buyer
  House->>Orig: safeTransfer triggerFee from contract
  Note over House: A escrow short by fee
```

## Impact

Loss of principal to other concurrent auctions (judge: high). Last auctions may be unable to settle due to insufficient balance. Originator is overpaid from others' funds.

## Taxonomy

- genome: single-function, fee-theft, use-reentrancy-guard, integer-bounds, liquidation-underwater, reentrancy-guard
- sector: lending, nft, nft-lending, token
- severity: high
- platform: code4rena

## Fix

**Pull the trigger fee from the buyer in settleWithBuyout.** `settleWithBuyout` pays the
originator's `triggerFee` with `asset.safeTransferFrom(msg.sender, _auction.originator, fee)`,
the same way it already pulls the other lenders' repayment from the buyer. That one call is the
only code change (two comments that called the line a bug are reworded); the storage layout and
the interface are unchanged. This is the fix Gondi shipped: "Change to `safeTransferFrom` buyer",
confirmed in the [mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/54).

```diff
-        // @> VULN: triggerFee paid from the CONTRACT balance via safeTransfer,
-        // not from the buyer via safeTransferFrom. Steals escrow belonging to
-        // other auctions sharing this balance.
-        // FIX: asset.safeTransferFrom(msg.sender, _auction.originator, fee);
+        // FIX: the buyer (msg.sender) pays the triggerFee with safeTransferFrom,
+        // like the repayments above. The fee no longer comes out of the
+        // contract balance that holds other auctions' escrow.
+        // (Gondi's mitigation of H-05: "Change to safeTransferFrom buyer".)
         uint256 fee = (totalOwed * _auction.triggerFee) / _BPS;
-        asset.safeTransfer(_auction.originator, fee);
+        asset.safeTransferFrom(msg.sender, _auction.originator, fee);
```

**Why it stops the exploit.** The harm needs the 10 USDC fee for auction B to leave the house's
shared balance, which also holds auction A's 1000 USDC escrow. With the fix the fee must come from
the buyer. The buyer in the PoC approved only the 100 USDC it repays to B's other lender, so the
fee pull fails the token's allowance check with `allow` and the whole run is rolled back:
originator B receives 0 USDC and no auction's escrow moves. An honest buyer who approves
repayment plus fee (110 USDC) settles normally and the house keeps all 1100 USDC of escrow.

**Provenance.** Code4rena 2024-04 Gondi H-05 recommends `safeTransferFrom()` from the sender.
Gondi confirmed it and fixed it on branch `fix/50` of its contracts repo, listed in the
[2024-05 mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation); the reviewers
(oakcobalt, minhquanym, bin2chen) confirmed the mitigation. The shipped diff passes `buyer` as the
`from` argument; in this reduction the buyer is `msg.sender`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.sol](patch/src/test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.sol);
[test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew_patch.sol](test/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_settleWithBuyout_steals_triggerFee_from_other_auction` (control, original code) | PASS: originator B paid 10e18 from the house balance; shared escrow 10e18 short |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `allow`; originator B holds 0, the exploit keeps its 1200e18, no auction left open |
| `test_patched_buyoutChargesBuyerAndKeepsEscrow` (functionality) | PASS: buyer pays 100e18 repayment + 10e18 fee, B settles, house keeps 1100e18 of A + B escrow |
| `test_patched_buyoutWithoutFeeReverts` (functionality) | PASS: a buyout funded for the repayment only reverts with `allow`; escrow stays at 1050e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed auction house. "Go to the fix" stops on the fee transfer that now
pulls from the buyer and reverts.

## Sources

- [AuditVault finding #35207](https://github.com/Auditware/AuditVault/blob/main/findings/35207-h-05-triggerfee-is-stolen-from-other-auctions-during-settlew.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi](https://github.com/code-423n4/2024-04-gondi) `settleWithBuyout` triggerFee payment
