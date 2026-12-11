# Primev — Overpayment to bidder in `slash` due to incorrect amount transfer

> **Vulnerability classes:** vuln/logic/wrong-transfer-amount · vuln/accounting/fee · vuln/logic/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo_exp.sol](test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.md -->
<!-- date: 2024-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cantina` · `has/poc` · `severity/high` · `sector/staking` · genome: `wrong-condition` · `direct-drain` · `account-signer` · `fee-accounting` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — slash pays full `amt` to the bidder while only debiting `residualAmt + fee` from provider stake; excess drains registry ETH |
| **Protocol** | [Primev](https://cdn.cantina.xyz/reports/cantina_competition_private_primev.pdf) — `ProviderRegistry.slash` |
| **Vulnerable code** | `bidder.call{value: amt}` should be `residualAmt` |
| **Bug class** | Wrong transfer amount after correct residual computation |
| **Finding** | Cantina — Primev · #46246 · reporter **Nexarion** |
| **Report** | [Cantina Primev PDF](https://cdn.cantina.xyz/reports/cantina_competition_private_primev.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.md) |
| **Status** | Audit finding. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `slash` computes `residualAmt = amt * residualBidPercentAfterDecay / 100%`.
2. Provider stake is reduced by `residualAmt + fee` (correct).
3. Bidder is paid **`amt`** instead of **`residualAmt`**.
4. With 50% decay, bidder gets 1 ETH instead of 0.5 ETH — 0.5 ETH excess from the registry.

---

## The vulnerable code

```solidity
uint256 residualAmt = (amt * residualBidPercentAfterDecay) / ONE_HUNDRED_PERCENT;
// ... debit residualAmt + fee from providerStake ...
(bool ok, ) = bidder.call{value: amt}(""); // @> VULN: should be residualAmt
```

**Fix:** transfer `residualAmt` to the bidder.

---

## Root cause

Residual/decay accounting is applied to the provider debit but not to the
bidder credit — asymmetric transfer.

## Preconditions

- Provider has stake ≥ slash amount.
- Caller is authorized preconf manager.
- `residualBidPercentAfterDecay < 100%`.

## Attack walkthrough

1. Provider stakes 2 ETH.
2. Slash 1 ETH with 50% residual → residualAmt = 0.5 ETH.
3. Bidder receives 1 ETH; provider loses only residual+fee.
4. Registry ETH short by the excess payment.

## Diagrams

```mermaid
flowchart TD
  A["slash amt=1 ETH residual%=50"] --> B["residualAmt = 0.5 ETH"]
  B --> C["providerStake -= residualAmt + fee"]
  B --> D{"bidder payment"}
  D -->|"BUG"| E["send amt = 1 ETH"]
  D -->|"FIX"| F["send residualAmt = 0.5 ETH"]
  E --> G["registry overpays 0.5 ETH"]
```

## Impact

Repeated slashes with decay drain the registry's ETH balance (other providers'
stakes / protocol float).

## Fix

**Pay the bidder the decayed residual amount, not the full slash amount.** The payment in
`slash()` uses `residualAmt`, the amount (plus fee) it already debits from the provider's stake.
That one line is the only change: the residual and fee arithmetic, the storage layout and the
interface are as before. This is the fix Primev shipped
([mev-commit commit 81cfa8a](https://github.com/primev/mev-commit/commit/81cfa8a59aec5036b3be7d0250907cdcb8e84cfa), PR #521).

```diff
         providerStake[provider] -= totalDeduct;
 
         // FIX: (bool ok, ) = bidder.call{value: residualAmt}("");
-        (bool ok, ) = bidder.call{value: amt}(""); // @> VULN: pays full `amt` to bidder instead of the decayed `residualAmt`
+        (bool ok, ) = bidder.call{value: residualAmt}(""); // FIX: pay the decayed `residualAmt` that was debited, not the full `amt`
         require(ok, "send bidder");
```

**Why it stops the exploit.** The harm is the gap between what the bidder is paid and what the
provider is debited: a 1 ETH slash at 50% residual debits 0.5 ETH + 0.025 ETH fee but paid out
1 ETH, leaving the registry with 1 ETH against a 1.475 ETH remaining stake. With the fix the
bidder receives 0.5 ETH, so the run's check that it got the full 1 ETH
(`require(received == SLASH_AMT)`) reverts with `bidder should get full amt (bug)` and the whole
run is rolled back. Repeating the same slash on the patched registry leaves it holding 1.5 ETH
against a 1.475 ETH stake.

**Provenance.** Primev's commit changes `payable(bidder).send(amt)` to `send(residualAmt)` in
`ProviderRegistry.slash`, together with the amount used by its failed-send fallback
(`TransferToBidderFailed` event and `bidderSlashedAmount` credit). The PoC's reduced `slash`
pays with `call` and has no fallback, so the patch makes the same `amt` → `residualAmt` change
on its single payment line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.sol](patch/src/test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.sol);
[test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo_patch.sol](test/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: bidder receives the full 1 ETH for a 50% residual slash (0.5 ETH overpaid) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bidder should get full amt (bug)`; bidder 0, Exploit keeps its 3 ETH; the same slash then pays 0.5 ETH, stake 1.475 ETH, registry 1.5 ETH |
| `test_patched_slashPaysResidualAndKeepsOtherStakesBacked` (functionality) | PASS: 100% residual pays the full 1 ETH; 0.5 ETH at 30% pays 0.15 ETH; the registry pays out exactly 1.15 ETH and the other provider's 3 ETH stake stays backed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed registry. "Go to the fix" stops on the payment that now sends
`residualAmt`.

## Sources

- [AuditVault finding #46246](https://github.com/Auditware/AuditVault/blob/main/findings/46246-overpayment-to-bidder-in-slash-function-due-to-incorrect-amo.md)
- [Cantina Primev report](https://cdn.cantina.xyz/reports/cantina_competition_private_primev.pdf)
- Reduced source: Primev `ProviderRegistry.slash` (Cantina competition codebase)
