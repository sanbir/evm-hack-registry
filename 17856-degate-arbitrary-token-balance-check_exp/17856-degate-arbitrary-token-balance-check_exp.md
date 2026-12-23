# DeGate — arbitrary token integration can lock deposits

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17856-token-management-diculties-caused-by-the-addition-of-arbitra.md -->
<!-- date: 2022-11 -->

> **Vulnerability classes:** vuln/input-validation/missing · vuln/logic/state-update · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 17856-degate-arbitrary-token-balance-check invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | A deflationary-token deposit is over-credited and cannot be withdrawn |
| Vulnerable contract | ExchangeV3 (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/17856-degate-arbitrary-token-balance-check.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2022-11 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/input-validation/missing · vuln/logic/state-update · vuln/dos/frozen-funds |

## TL;DR

Any user can add a token before its special balance check is enabled. A 10% deflationary transfer credits 100 while only 90 arrives, leaving the credited withdrawal permanently under-collateralized.

## Background

AuditVault finding [17856-degate-arbitrary-token-balance-check](https://github.com/Auditware/AuditVault/blob/main/findings/17856-token-management-diculties-caused-by-the-addition-of-arbitra.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/17856-degate-arbitrary-token-balance-check.sol](test/17856-degate-arbitrary-token-balance-check.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

Token integration is permissionless but the checkBalance flag defaults false; accounting trusts nominal amount rather than received balance.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. Add an arbitrary token, deposit 100 (90 received), then attempt withdrawal of 100 and observe the locked balance.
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

**Credit the balance change the exchange measured, for every token.** `deposit` credits
`physicalBalance - beforeBalance`, the amount that actually arrived, instead of the nominal
`amount`. That one line is the whole code change (the `// @> VULN` comment in `addToken` is
reworded, since adding a token is harmless once deposits credit what arrives): the owner's
per-token `checkBalance` flag, the storage layout and the interface are as before.

```diff
         if (checkBalance[token]) {
             require(physicalBalance - beforeBalance == amount, "balance check");
         }
-        creditedBalance += amount;
+        creditedBalance += physicalBalance - beforeBalance; // FIX: credit what arrived, for every token
     }
```

**Why it stops the exploit.** The harm needs a token that anyone added and whose balance check
the owner has not yet turned on: a 100 deposit of a 10%-deflationary token is credited 100
while only 90 arrives, and the credited 100 can never be withdrawn. With the fix the same
deposit is credited 90, so credit and holdings stay equal whether or not the flag was set in
time. The run's check that it was credited 100 (`require(creditedBalance == 100)`) reverts with
`deposit was not credited`, and the whole run is rolled back: nothing credited, nothing held,
no locked withdrawal. Repeating the same steps after the revert credits 90 against 90 held.

**Provenance.** Trail of Bits (TOB-DeGate-4) recommended warning users about the limitation or
disallowing the addition of arbitrary tokens. The report's Detailed Fix Log records the issue as
"Risk accepted by the client": DeGate added a front-end warning and changed no code, so there is
no protocol fix to adopt. Restricting `addToken` does not hold in this model (the exploit
deploys the exchange and there is no owner). The patch is ours and removes the root cause the
finding names, a balance check that is opt-in per token: it credits the measured balance change
for every token, which is what DeGate's own `checkBalance` path in
`DefaultDepositContract.deposit` already computes (`amountReceived = balanceAfter - balanceBefore`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17856-degate-arbitrary-token-balance-check.sol](patch/src/test/17856-degate-arbitrary-token-balance-check.sol);
[test/17856-degate-arbitrary-token-balance-check_patch.sol](test/17856-degate-arbitrary-token-balance-check_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: 100 credited, 90 held, withdrawal of the credited 100 reverts |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deposit was not credited`; nothing credited or held; the same deposit then credits 90 against 90 held |
| `test_patched_creditedDepositIsWithdrawable` (functionality) | PASS: deposits of 100 and 50 credit 90 + 45 = 135, all 135 withdraw; the owner's strict `checkBalance` still rejects a short transfer |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed exchange. The changed line is `ExchangeV3` line 25 (marked + in the
Source pane). The `ExchangeV3` that `Exploit` creates has no source view of its own in the
Playground, so "Go to the fix" stops on the `exchange.deposit` call (line 47) that runs the
patched deposit, now credited at the 90 that arrived.

## How to reproduce

```bash
cd 17856-degate-arbitrary-token-balance-check_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/17856-degate-arbitrary-token-balance-check.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/17856-token-management-diculties-caused-by-the-addition-of-arbitra.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/DeGate.pdf)
- Reduced local source: [test/17856-degate-arbitrary-token-balance-check.sol](test/17856-degate-arbitrary-token-balance-check.sol)
- Forge regression: [test/17856-degate-arbitrary-token-balance-check_exp.sol](test/17856-degate-arbitrary-token-balance-check_exp.sol)

