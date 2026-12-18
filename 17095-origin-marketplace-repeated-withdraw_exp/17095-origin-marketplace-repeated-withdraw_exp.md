# Origin — listing deposit can be withdrawn repeatedly

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17095-marketplace-ogn-balance-is-drainable-through-withdrawlisting.md -->
<!-- date: 2022-01 -->

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/missing-check · vuln/logic/wrong-condition

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 17095-origin-marketplace-repeated-withdraw invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | The marketplace's 100 OGN reserve is drained by replaying one 20 OGN withdrawal |
| Vulnerable contract | Marketplace (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/17095-origin-marketplace-repeated-withdraw.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2022-01 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/logic/state-update · vuln/logic/missing-check · vuln/logic/wrong-condition |

## TL;DR

withdrawListing authorizes the deposit manager but never marks the listing withdrawn. The same deposit can be transferred six times, draining the marketplace reserve.

## Background

AuditVault finding [17095-origin-marketplace-repeated-withdraw](https://github.com/Auditware/AuditVault/blob/main/findings/17095-marketplace-ogn-balance-is-drainable-through-withdrawlisting.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/17095-origin-marketplace-repeated-withdraw.sol](test/17095-origin-marketplace-repeated-withdraw.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

The function transfers listing.deposit without a consumed/withdrawn state transition.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. Create a 20-unit listing, repeat withdrawListing six times, and recover 120 units against a 100-unit reserve.
2. The `run()` method requires the broken invariant and sets `confirmed`; the Forge trace records a passing test at [output.txt:355](output.txt).
3. The remediation is to validate the accounting/state transition before accepting the external call or to consume the one-time state.

## Diagrams

```mermaid
flowchart TD
    A["Attacker invokes public path"] --> B["Vulnerable state transition"]
    B --> C["Inconsistent accounting or revert"]
    C --> D["Reported protocol harm"]
```

## Remediation

Validate external addresses and returned balances before updating state, and make each one-time transition explicit. Add invariant tests covering zero/deflationary/epoch-boundary inputs.

## Fix

**Zero the listing deposit before paying it out.** `withdrawListing` copies `listingDeposit` to
a local, sets it to 0 and then moves the local amount. Nothing else changes: the storage layout,
the interface and the `depositManager` / target checks are as before. This is the fix Origin
shipped in `V01_Marketplace` ([commit bd60260](https://github.com/OriginProtocol/origin/commit/bd60260336feed7cc55bffffff3b953eec0a50f5)).

```diff
     function withdrawListing(uint256, address target, bytes32) external {
         require(msg.sender == depositManager, "Must be depositManager");
         require(target != address(0), "No target");
-        // @> VULN: no withdrawn flag is checked before transferring listing.deposit.
-        marketplaceBalance -= listingDeposit;
-        balances[target] += listingDeposit;
+        uint256 deposit = listingDeposit;
+        listingDeposit = 0; // FIX: Prevent multiple deposit withdrawals
+        marketplaceBalance -= deposit;
+        balances[target] += deposit;
     }
```

**Why it stops the exploit.** The drain needs every repeat of `withdrawListing` to pay the same
20 deposit again. With the fix the first call refunds the 20 and leaves `listingDeposit` at 0, so
the other five calls still pass the `depositManager` check but move 0. The exploit recovers 20,
not 120, its check `require(recovered == 120)` reverts with `listing was not withdrawn repeatedly`,
and the marketplace keeps its 100 reserve. Run outside that check, the six withdrawals pay 20 in
total and the reserve stays at 100.

**Provenance.** Trail of Bits recommended a flag that marks a listing as withdrawn, checked
before each withdrawal. Origin zeroed the deposit instead: `listing.deposit = 0; // Prevent
multiple deposit withdrawals` first appeared in the new `V01_Marketplace`
([commit 35ac9dc](https://github.com/OriginProtocol/origin/commit/35ac9dcae72316cd455219fbe8c50faf0432869f),
after the token transfer), and commit bd60260 ("Update Marketplace contract to use CEI pattern")
moved it before the transfer through a local `deposit`. The deployed `V00_Marketplace` source
was left unchanged. The patch applies that final form to this PoC's single-listing Marketplace.
A zeroed deposit also serves as the withdrawn flag: a repeat call has nothing left to pay.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17095-origin-marketplace-repeated-withdraw.sol](patch/src/test/17095-origin-marketplace-repeated-withdraw.sol);
[test/17095-origin-marketplace-repeated-withdraw_patch.sol](test/17095-origin-marketplace-repeated-withdraw_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: six withdrawals recover 120, the 100 reserve is drained to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `listing was not withdrawn repeatedly`; reserve stays 100, attacker paid 0; the same six withdrawals outside the check pay 20 in total |
| `test_patched_depositIsRefundedOnce` (functionality) | PASS: only the deposit manager can withdraw; the 20 deposit is refunded once, a repeat pays 0, a later 30 listing is refunded; reserve back to 100 each time |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Marketplace. "Go to the fix" stops on the second `withdrawListing`
call, which now pays nothing; the Marketplace's changed lines are in "View the fix".

## How to reproduce

```bash
cd 17095-origin-marketplace-repeated-withdraw_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/17095-origin-marketplace-repeated-withdraw.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/17095-marketplace-ogn-balance-is-drainable-through-withdrawlisting.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/origin.pdf)
- Reduced local source: [test/17095-origin-marketplace-repeated-withdraw.sol](test/17095-origin-marketplace-repeated-withdraw.sol)
- Forge regression: [test/17095-origin-marketplace-repeated-withdraw_exp.sol](test/17095-origin-marketplace-repeated-withdraw_exp.sol)
