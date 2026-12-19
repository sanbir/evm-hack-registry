# Prophet — a pledge can name its own bond token and still take the USDC dispute bond

> **Vulnerability classes:** `vuln/input-validation/missing` · `vuln/logic/missing-validation`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i_exp.sol](test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.md -->
<!-- date: 2024-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1 wei of an attacker token wins the dispute and takes the proposer's **1,000 USDC** |
| **Protocol** | Wonderland Prophet, `BondEscalationResolutionModule.pledge` |
| **Vulnerable code** | deadline and bond token are read from the caller request, which is not compared to `dispute.requestId` |
| **Bug class** | Module validation trusts attacker-supplied request data |
| **Finding** | Trail of Bits — Wonderland Prophet, May 2024 · id 41793 |
| **Report** | [Trail of Bits review](https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`pledgeAgainstDispute` checks that the dispute argument matches the stored dispute, then decodes the bond token and the pledging deadline from a separate `request` argument. It never hashes that request and compares it to `dispute.requestId`.

The honest request's deadline has already passed. The attacker passes their own ERC-20 and a deadline that is still open, pledges 1 wei, and `resolve` pays them the 1,000 USDC that was bonded on the dispute. A fixed module reverts with `request mismatch` before any token moves.

## The vulnerable code

```solidity
require(supplied.requestId == dispute.requestId, "dispute");
Request memory params = request;
uint256 deadline = ESCALATION_START + params.timeUntilDeadline; // @> VULN
ERC20(params.bondToken).transferFrom(msg.sender, address(this), amount);
activeToken = params.bondToken;
```

```diff
 Request memory params = request;
+bytes32 got = keccak256(abi.encode(params));
+require(got == dispute.requestId, "request mismatch");
 uint256 deadline = ESCALATION_START + params.timeUntilDeadline;
```

## Attack walkthrough

1. The module holds 1,000 USDC posted for the honest pricing request. Escalation started at timestamp 1, so the real window is over.
2. The attacker builds a request whose id does not match, whose bond token is EVIL, and whose `timeUntilDeadline` is `block.timestamp`.
3. `pledgeAgainstDispute` accepts it. The deadline check uses the fake window. `transferFrom` pulls 1 wei of EVIL.
4. `activeToken` is now EVIL and the against-side leads.
5. `resolve` sends the USDC pot to the caller.

## Diagrams

```mermaid
flowchart TD
  A["Honest dispute escrows 1000 USDC"] --> B["Attacker passes a request with their own token"]
  B --> C["Request hash is not compared to dispute.requestId"]
  C --> D["One wei of EVIL is pledged inside a fake window"]
  D --> E["resolve pays the attacker the USDC bond"]
```

## Impact

Anyone can out-pledge a dispute with a token they minted and take the honest side's bond. Here that bond is 1,000 USDC, paid for 1 wei of EVIL. The same missing check is what the review flags on the other resolution modules.

## Fix

**Check the request hash against the dispute's request id.** `pledgeAgainstDispute` computes `keccak256(abi.encode(request))` and requires it to equal `dispute.requestId` before it reads `bondToken` or `timeUntilDeadline`. Storage layout and the function arguments are unchanged. This is the check Wonderland shipped: Trail of Bits marked TOB-WOND-4 resolved in PR 51 ([fix review](https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf)).

```diff
         require(supplied.requestId == dispute.requestId, "dispute");
         Request memory params = request;
-        uint256 deadline = ESCALATION_START + params.timeUntilDeadline; // @> VULN: deadline and bond token come from a request that was never checked against dispute.requestId
+        bytes32 got = keccak256(abi.encode(params));
+        require(got == dispute.requestId, "request mismatch");
+        uint256 deadline = ESCALATION_START + params.timeUntilDeadline;
         if (block.timestamp >= deadline) revert("BondEscalationResolutionModule_PledgingPhaseOver");
         ERC20(params.bondToken).transferFrom(msg.sender, address(this), amount);
```

**Why it stops the exploit.** `run()` still passes a request whose bond token is EVIL and whose deadline is still open. That request's hash is not the dispute id, so `pledgeAgainstDispute` reverts with `request mismatch` before `transferFrom`. The module keeps its 1,000 USDC, `activeToken` stays unset, and `againstOf(EVIL)` stays 0. A request that does hash to the dispute id still pledges that request's own token, and a pledge after `ESCALATION_START + timeUntilDeadline` still reverts with `BondEscalationResolutionModule_PledgingPhaseOver`.

**Provenance.** `ValidatorLib._validateDispute` in prophet-core 0.0.0-5e1cf557 sets the request id to `keccak256(abi.encode(request))` and reverts `ValidatorLib_InvalidDisputeBody` unless `dispute.requestId` equals it. `BondEscalationResolutionModule._pledge` in prophet-modules 0.0.0-e52f8cce calls that check before decoding the bond token or the deadline. The prophet-modules repository is no longer public; the fix review is the record that PR 51 resolved the finding. This module uses the same comparison and the string `request mismatch`, which `BondEscalationResolutionModuleFixed` already uses. It does not add the oracle `disputeCreatedAt` existence check, because this model has no oracle. `BondEscalationResolutionModuleFixed` is unchanged.

**Verified with Foundry.** The patched copy is
[patch/src/test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.sol](patch/src/test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.sol).
[test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i_patch.sol](test/41793-arbitrary-request-data-can-be-provided-to-module-functions-i_patch.sol)
runs the same `Exploit` against it. The original test is the control.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_fake_request_takes_the_usdc_bond` (control, original code) | PASS: attacker holds 1,000 USDC, module balance is 0, `activeToken` is EVIL |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `request mismatch`; module keeps 1,000 USDC, attacker USDC stays 0, `againstOf(EVIL)` stays 0 |
| `test_patched_honestRequestStillPledgesAndResolves` (functionality) | PASS: a matching request pledges 10 USDC (module holds 1,010); a mismatched request and a closed window move nothing; `resolve` pays the pledger 1,010 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" stops on the `request mismatch` check.

## Sources

- [AuditVault 41793](https://github.com/Auditware/AuditVault/blob/main/findings/41793-arbitrary-request-data-can-be-provided-to-module-functions-i.md)
- [Trail of Bits, Wonderland Prophet, May 2024](https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf)
- Blamed function: `BondEscalationResolutionModule._pledge`, as quoted in that review
