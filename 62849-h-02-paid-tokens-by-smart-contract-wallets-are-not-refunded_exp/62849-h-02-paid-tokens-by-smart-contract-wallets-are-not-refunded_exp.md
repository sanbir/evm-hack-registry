# Etherspot: A smart-contract wallet's partial invoice payment (40e18 tokens) is permanently locked in 

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded.md -->

## Root cause

A smart-contract wallet's partial invoice payment (40e18 tokens) is permanently locked in InvoiceManager when a SETTLER cancels the stuck invoice: cancelInvoice deletes all credited-token accounting with no refund to the paying wallet, and the only exit (emergencyWithdraw) sweeps to the admin.

```solidity
    }

    // ─────────────── VERBATIM from InvoiceManager.sol L272-279 ───────────────
    // The only exit for stranded tokens: sweeps to the admin (msg.sender), NOT
    // back to the paying smart wallet. Not a refund path for the SCW.
    function emergencyWithdraw(address _token, uint256 _amount) external onlyRole(DEFAULT_ADMIN_ROLE) {
```

## Why it's exploitable here

A smart-contract wallet's partial invoice payment (40e18 tokens) is permanently locked in InvoiceManager when a SETTLER cancels the stuck invoice: cancelInvoice deletes all credited-token accounting with no refund to the paying wallet, and the only exit (emergencyWithdraw) sweeps to the admin.

## Attack path

```mermaid
flowchart TD
  S0["Declare credible-account role"]
  S1["Mark invoice open for solver"]
  S2["Grant admin role to owner"]
  S3["Credit paid tokens to invoice"]
  S4["Check if token fully paid"]
  H["A smart-contract wallet's partial invoice payment (40e18 tokens) is pe"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L124** — Declare credible-account role: Setup: defines the `CREDIBLE_ACCOUNT_ROLE` constant used to gate access on the invoice manager.
2. **L171** — Mark invoice open for solver: Records that a solver's session key now has an open invoice — the object a smart-contract wallet later pays into.
3. **L192** — Grant admin role to owner: Setup: constructor gives the owner `DEFAULT_ADMIN_ROLE`, the same role that controls the only fund-exit path.
4. **L225** — Credit paid tokens to invoice: `creditTokensToInvoice` books a paying wallet's tokens against the invoice — where the wallet's 40e18 partial payment is recorded.
5. **L251** — Check if token fully paid: Compares `creditedAmount` against the required `amount` to decide whether this invoice token line is fully settled.
6. **L283** — Cancel wipes credited accounting: `cancelInvoice` deletes the whole invoice record, erasing the wallet's credited-token balance with no refund to the payer.
7. **L307** — Only exit sweeps to admin: `emergencyWithdraw` is the sole way tokens leave, and it sends them to the admin role — never back to the locked-out payer.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A smart-contract wallet's partial invoice payment (40e18 tokens) is permanently locked in InvoiceManager when a SETTLER cancels the stuck in**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Refund the smart wallet's credited tokens when an invoice is cancelled.** `cancelInvoice` now
transfers each token's `creditedAmount` back to the `smartWallet` stored in the invoice before it
deletes the accounting. Nothing else changes: no new state, event or function, and the storage
layout and interface are the same.

```diff
         bytes32 bidHash = invoice.data.bidHash;
         address solver = invoice.data.solver;
+        address smartWallet = invoice.data.smartWallet; // FIX: the payer stored in InvoiceData
+
+        // FIX: return every credited amount to the paying smart wallet before the accounting is wiped
+        InvoiceTokenData[] storage tokens = invoiceTokenData[_sessionKey];
+        for (uint256 i; i < tokens.length; ++i) {
+            uint256 credited = tokens[i].creditedAmount;
+            if (credited > 0) IERC20(tokens[i].token).transfer(smartWallet, credited);
+        }
 
         delete invoices[_sessionKey];
-        delete invoiceTokenData[_sessionKey]; // @> wipes all credited-token accounting; tokens the SCW already paid in are NEVER refunded
+        delete invoiceTokenData[_sessionKey]; // credited tokens were refunded to the smart wallet above
         delete bidHashToSessionKey[bidHash];
         _removeSolverInvoice(solver, _sessionKey);
```

**Why it stops the exploit.** The harm comes from `cancelInvoice` deleting `invoiceTokenData`
while the wallet's 40e18 partial payment is still held by `InvoiceManager`, with no record left
of whose it is. With the fix the credited 40e18 is sent back to the wallet first, so after the
cancel the wallet holds 40e18 again and `InvoiceManager` holds 0. The PoC's run requires the
wallet to have lost its payment, so it reverts with `SCW must be debited its full partial
payment` and no `LOCKED-USDC` is marked. Settlement is unchanged: a fully credited invoice still
pays the solver, and a partial one still cannot settle.

**Provenance.** Shieldify's recommendation for H-02 is to return the credited amount to the
original `SmartWallet` stored in `InvoiceData`; the team marked the finding "Fixed"
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md)).
The report's fixes-review commit
([4d4babe](https://github.com/etherspot/etherspot-modular-accounts/tree/4d4babe5ae1db9f690ade6f8f68ca4c5f4089ffb))
and the current `master` leave `InvoiceManager.cancelInvoice` unchanged. The related change in
that commit is `CredibleAccountModule.updateSessionValidUntil`, which lets an `ORCHESTRATOR`
extend an unclaimed session so the remaining tokens can still be claimed and the invoice
settled. That module is not part of this PoC, and it does not help once an invoice is
cancelled, so the patch follows the audit recommendation in `cancelInvoice`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded.sol](patch/src/test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded.sol);
[test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded_patch.sol](test/62849-h-02-paid-tokens-by-smart-contract-wallets-are-not-refunded_patch.sol)
runs the same `Exploit` against it and replays its steps.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_scwPartialPaymentLockedOnCancel` (control, original code) | PASS: wallet debited 40e18, 40e18 stuck in `InvoiceManager`, invoice deleted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `SCW must be debited its full partial payment`; replayed steps leave the wallet with 40e18 and `InvoiceManager` with 0 |
| `test_patched_settleAndCancelStillWork` (functionality) | PASS: a cancel refunds only that invoice's 30e18, an unpaid invoice cancels without transfers, a fully credited invoice still settles 100e18 to the solver |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the refund transfer in
`cancelInvoice`.
