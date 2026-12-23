# Origin — arbitrary ERC20 can block offer finalization

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17097-remote-code-execution-through-arbitrary-erc20-implementation.md -->
<!-- date: 2022-01 -->

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/dos/frozen-funds · vuln/input-validation/missing

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 17097-origin-malicious-erc20-finalization-dos invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | An accepted offer cannot settle when its arbitrary currency reverts on transfer |
| Vulnerable contract | Origin Marketplace (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/17097-origin-malicious-erc20-finalization-dos.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2022-01 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/dependency/unsafe-external-call · vuln/dos/frozen-funds · vuln/input-validation/missing |

## TL;DR

Offers store any ERC20 address. A malicious token that always reverts on transfer is called during finalization, permanently blocking settlement without an alternate revoke path.

## Background

AuditVault finding [17097-origin-malicious-erc20-finalization-dos](https://github.com/Auditware/AuditVault/blob/main/findings/17097-remote-code-execution-through-arbitrary-erc20-implementation.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/17097-origin-malicious-erc20-finalization-dos.sol](test/17097-origin-malicious-erc20-finalization-dos.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

makeOffer accepts untrusted currency and finalize performs mandatory transfer calls to it.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. Create an offer with MaliciousERC20, invoke finalize, and catch the token's revert; finalized remains false.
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

**Settle the offer without calling its currency, and let the recipient pull the payout.**
`finalize()` no longer calls `transfer` on the offer's currency. It credits the payout to
`owed[currency][msg.sender]` and sets `finalized`; the recipient collects the tokens later with a new
`withdraw(token)`. The existing state variables and `makeOffer` are unchanged; the `owed` mapping is
appended after them.

```diff
     function finalize() external {
-        // @> VULN: arbitrary offer.currency is called during finalization with no escape hatch.
-        require(IERC20Arbitrary(currency).transfer(msg.sender, value), "Transfer failed");
+        // FIX: settling makes no call to the offer's currency; the payout is credited and pulled later.
+        owed[currency][msg.sender] += value;
         finalized = true;
     }
+
+    // FIX: payouts owed per currency and recipient (appended after the existing state).
+    mapping(address => mapping(address => uint256)) public owed;
+
+    function withdraw(address token) external {
+        uint256 amount = owed[token][msg.sender];
+        owed[token][msg.sender] = 0;
+        require(IERC20Arbitrary(token).transfer(msg.sender, amount), "Transfer failed");
+    }
```

**Why it stops the exploit.** The attack relies on `finalize()` calling `transfer` on a token the
attacker controls, which reverts every time. The patched `finalize()` makes no call to the token, so
finalizing the offer of 100 `MaliciousERC20` succeeds and sets `finalized = true`. The PoC's
`run()` expects that call to fail; it now takes the "did not block" branch and reverts with
`malicious currency did not block finalization`. The malicious token can still make `withdraw` of
its own payout revert, but that payout is in the attacker's worthless token and nothing else waits
on it.

**Provenance.** Trail of Bits (TOB-Origin-003) recommended, short term, a way for the seller or
arbitrator to end an accepted offer without any call to the `_currency` contract and, long term, a
whitelist of allowed currencies. The report's fix log (Appendix D of the
[Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/origin.pdf))
records this finding as Risk Accepted: Origin said a whitelist of allowed ERC20 tokens would be
enforced in its client, so there is no on-chain fix to adopt. In this reduced model `finalize()` is
the only settlement path, so the patch applies the short-term intent there: settlement no longer
depends on the currency call, and the payout becomes a pull (the report's code-quality appendix
also suggests a pull-based design). A whitelist would not hold in this model: the PoC's `Exploit`
deploys the marketplace, so it would own the list.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/17097-origin-malicious-erc20-finalization-dos.sol](patch/src/test/17097-origin-malicious-erc20-finalization-dos.sol);
[test/17097-origin-malicious-erc20-finalization-dos_patch.sol](test/17097-origin-malicious-erc20-finalization-dos_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: `finalize()` reverts on the malicious transfer, `finalized` stays false |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `malicious currency did not block finalization`; the same offer then finalizes directly, with 100 recorded in `owed` |
| `test_patched_honestOfferSettlesAndPays` | PASS: an honest 100-token offer finalizes, `withdraw` pays the seller 100 and empties the escrow; a second `withdraw` pays nothing |
| `test_patched_maliciousCurrencyOnlyBlocksItsOwnPayout` | PASS: with a malicious offer finalized, only `withdraw(malicious)` reverts; the seller's 50-token payout in an honest currency still goes through |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed marketplace. "Go to the fix" stops on the exploit's
`marketplace.finalize()` call, which now returns normally: the marketplace is created during the run
and has no source view of its own, so the patched line that runs there (line 26,
`owed[currency][msg.sender] += value;`) is shown in the callout and in the same file above.

## How to reproduce

```bash
cd 17097-origin-malicious-erc20-finalization-dos_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/17097-origin-malicious-erc20-finalization-dos.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/17097-remote-code-execution-through-arbitrary-erc20-implementation.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/origin.pdf)
- Reduced local source: [test/17097-origin-malicious-erc20-finalization-dos.sol](test/17097-origin-malicious-erc20-finalization-dos.sol)
- Forge regression: [test/17097-origin-malicious-erc20-finalization-dos_exp.sol](test/17097-origin-malicious-erc20-finalization-dos_exp.sol)

