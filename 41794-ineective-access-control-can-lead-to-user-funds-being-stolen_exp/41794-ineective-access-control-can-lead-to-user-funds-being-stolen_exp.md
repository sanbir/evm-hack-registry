# BondEscalationAccounting — a self-created request drains the pledge escrow

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/access-control/broken-logic`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41794-ineective-access-control-can-lead-to-user-funds-being-stolen.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Wonderland Prophet |
| **Finding** | Trail of Bits, AuditVault 41794 |
| **Vulnerable code** | `onlyAllowedModule` |
| **Harm** | The caller takes 100000 USDC of pledges. An unlisted request and a fixed module both revert. |
| **Chain** | local synthetic |

## TL;DR

`onlyAllowedModule` asks the oracle whether `msg.sender` is a module on the request. Anyone can create a request and list their own address. `releasePledge` then treats that caller as authorized and transfers the dispute's pledge escrow. A request that lists someone else reverts. An accounting contract that accepts only one fixed module also reverts, and its 100000 stays put.

## The vulnerable code

```solidity
modifier onlyAllowedModule(bytes32 _requestId) {
    if (!ORACLE.allowedModule(_requestId, msg.sender)) revert AccountingExtension_UnauthorizedModule();
    _;
}
```

`allowedModule` is true when the address was stored on that request. `createRequest` is permissionless.

## Root cause

The modifier proves only that the caller wrote themselves onto some request. It does not prove that the caller is the dispute module the pledgers used.

## Preconditions

The accounting contract holds 100000 of pledged tokens. The attacker creates a request id and passes their own address as the module. `releasePledge` is external and guarded only by `onlyAllowedModule`.

## Attack walkthrough

1. The attacker calls `createRequest` with their own address.
2. `allowedModule` returns true for that pair.
3. `releasePledge` runs the modifier, passes, and transfers 100000 to the attacker.
4. The same function with a request that lists a different module reverts.
5. The control accounting accepts only one hardcoded module. The call reverts and the 100000 remains.

## Diagrams

```mermaid
flowchart TD
    A["Attacker creates a request"] --> B["Oracle lists the attacker"]
    B --> C["VULN: onlyAllowedModule passes"]
    C --> D["releasePledge sends 100000"]
    D --> E["Unlisted request and fixed module revert"]
```

## Impact

Pledgers lose the 100000 USDC held for the dispute. The attacker receives it in one call. Requests that do not list the attacker, and a module allowlist of one address, do not pay.

## Remediation

Do not derive module authorization from a request anyone can create. Pin the module addresses at deployment, as the review recommends.

## Fix

**Pin the module that may release a pledge at deployment.** `releasePledge` now reverts unless `msg.sender` is in `authorizedCallers`. The constructor writes `address(0xBEEF)` into that mapping, then the modifier still requires `allowedModule` for the request. One mapping is appended after the existing state. `releasePledge`'s signature and the constructor arguments stay as they are. `openRequests` is still stored and is no longer read for authorization.

```diff
 error AccountingExtension_UnauthorizedModule();
+error BondEscalationAccounting_UnauthorizedCaller();

     uint256 public constant PLEDGED = 100_000 ether;
+    mapping(address => bool) public authorizedCallers;

         pledged = PLEDGED;
+        authorizedCallers[address(0xBEEF)] = true; // FIX: pin the module at deployment
     }

     modifier onlyAllowedModule(bytes32 _requestId) {
-        if (openRequests) {
-            // @> VULN: any self-created request lists the caller as an allowed module
-            if (!oracle.allowedModule(_requestId, msg.sender)) revert AccountingExtension_UnauthorizedModule();
-        } else {
-            if (msg.sender != address(0xBEEF)) revert AccountingExtension_UnauthorizedModule();
-        }
+        if (!authorizedCallers[msg.sender]) revert BondEscalationAccounting_UnauthorizedCaller();
+        if (!oracle.allowedModule(_requestId, msg.sender)) revert AccountingExtension_UnauthorizedModule();
         _;
     }
```

**Why it stops the exploit.** `run()` still creates a request that lists the caller, and `allowedModule` is still true for that pair. `releasePledge` of 100000 then reads `authorizedCallers[msg.sender]`, which is false, and reverts with `BondEscalationAccounting_UnauthorizedCaller`. The accounting contract keeps its 100000 USDC and `pledged` stays 100000. The patched run's profit is 0.

**Provenance.** Trail of Bits recommended a module address set at deployment in place of `onlyAllowedModule` (TOB-WOND-5). The 22 August 2024 fix review records the issue resolved in PR 62: authorized callers are set in the constructor and `onlyAuthorizedCaller` gates the functions ([review PDF](https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf)). The modules repository is no longer public. The first published package with that change on `BondEscalationAccounting` is [`@defi-wonderland/prophet-modules` 0.0.0-7dd25d3a](https://cdn.jsdelivr.net/npm/@defi-wonderland/prophet-modules@0.0.0-7dd25d3a/solidity/contracts/extensions/BondEscalationAccounting.sol) (commit `7dd25d3a452d80def702949b9309e87ed1622acc`, 25 September 2024): `releasePledge` is `onlyAuthorizedCaller` and still checks `ORACLE.allowedModule`. The 31 August and 2 September 2024 packages still used only the request-list check. This PoC's constructor takes no caller list, and the attacker deploys the contract, so a constructor argument would let the attacker appoint themselves. The patch pins `address(0xBEEF)`, the module the synthetic already uses for the fixed instance.

**Verified with Foundry.** The patched copy is [patch/src/test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen.sol](patch/src/test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen.sol). [test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen_patch.sol](test/41794-ineective-access-control-can-lead-to-user-funds-being-stolen_patch.sol) runs the same `Exploit` against it. The control is the PoC's own `test_exploit`.

```bash
cd 41794-ineective-access-control-can-lead-to-user-funds-being-stolen_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `stolen` is 100000 ether; an unlisted request and the fixed instance both revert |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BondEscalationAccounting_UnauthorizedCaller`; the accounting contract keeps 100000 USDC and `pledged` stays 100000; the attacker balance stays 0 |
| `test_patched_pinnedModuleCanRelease` (pinned module still releases) | PASS: `address(0xBEEF)` releases 40000 and 60000 stays escrowed; a caller who listed themselves reverts `UnauthorizedCaller`; the pinned module on a request that lists someone else reverts `UnauthorizedModule` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed accounting contract. "Go to the fix" stops on the `authorizedCallers` check that reverts.

## How to reproduce

```bash
cd 41794-ineective-access-control-can-lead-to-user-funds-being-stolen_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41794-ineective-access-control-can-lead-to-user-funds-being-stolen.md
- Trail of Bits review: https://github.com/trailofbits/publications/blob/master/reviews/2024-05-wonderland-prophet-securityreview.pdf
