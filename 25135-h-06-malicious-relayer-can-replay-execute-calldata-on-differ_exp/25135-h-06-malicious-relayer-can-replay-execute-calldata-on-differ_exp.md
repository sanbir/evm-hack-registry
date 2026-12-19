# Connext execute pays the same fast-transfer on a second domain

> **Vulnerability classes:** vuln/bridge/replay · vuln/auth/signature-replay

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ.md -->
<!-- date: 2022-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 2000 USDC of router liquidity paid for one 1000 transfer: 1000 on the destination domain and 1000 replayed |
| **Vulnerable contract** | `BridgeFacet.execute` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | transferId does not bind the executing domain, so a router signature replays |

## TL;DR

`execute` rebuilds `transferId` from the canonical token id and checks the router signature against that id. It never compares `s.domain` with `CallParams.destinationDomain`. Every registered local USDC maps to the same canonical id, so changing `ExecuteArgs.local` keeps the signature valid. One signed fast-transfer of 1000 pays Optimism and then Polygon. The recipient holds 2000. A facet that requires the destination domain pays only the first 1000 and reverts the replay.

## Background

Code4rena, June 2022 Connext. `BridgeFacet.execute` and `_getTransferId`. Fast liquidity is provided by routers whose signatures cover the transfer id, not the facet that happens to receive the calldata. The sponsor confirmed the missing `s.domain` check and fixed it in `bc241f8`.

## The vulnerable code

```solidity
function _getTransferId(ExecuteArgs calldata _args) private view returns (bytes32) {
    (uint32 tokenDomain, bytes32 tokenId) = s.tokenRegistry.getTokenId(_args.local);
    return _calculateTransferId(_args.params, _args.amount, _args.nonce, tokenId, tokenDomain, _args.originSender);
}
```

`execute` then transfers `amount` of the local liquidity. `s.domain` is not read in that check.

## Root cause

`getTokenId` returns one canonical domain and id for every local representation. The executing facet's own domain is not part of the signed id, and each chain has a separate `executed` map, so the single-domain replay guard does not stop the second payment.

## Preconditions

- The same router signature is valid anywhere the canonical id matches.
- Both domains hold liquidity for a local asset registered to that canonical id.
- Anyone who can submit `execute` can replay the calldata. The function is not admin-gated.

## Attack walkthrough

1. A fast-transfer of 1000 is signed for destination domain 10. The local asset on that domain is the Optimism USDC representation.
2. Optimism `execute` resolves the local asset to the canonical id, accepts the signature, and pays 1000.
3. The same args are submitted to the Polygon facet with only `local` changed to the Polygon representation.
4. `previewTransferId` is unchanged. Polygon's domain is 137 and is not checked.
5. Polygon pays another 1000. The recipient's USDC balance is 2000.

## Diagrams

```mermaid
flowchart TD
    A["Signed fast-transfer of 1000 for domain 10"] --> B["Optimism execute pays 1000"]
    B --> C["local is switched to the Polygon representation"]
    C --> D["transferId is unchanged"]
    D --> E["VULN: Polygon execute pays 1000 with no domain check"]
    E --> F["Recipient holds 2000"]
    D --> G["Control requires domain equals destinationDomain"]
    G --> H["Polygon reverts and only 1000 is paid"]
```

## Impact

Router liquidity on the second domain is paid out and cannot be reconciled, because only the real destination domain can claim the bridged funds back. Here that is an extra 1000 USDC, for 2000 paid on a 1000 transfer. The domain check limits the payout to 1000 and reverts the second `execute`.

## Remediation

In the sanity checks, require `args.params.destinationDomain == domain` before marking the transfer spent or sending liquidity.

## Fix

**Reject execute unless this facet is the destination domain.** `execute` now requires `CallParams.destinationDomain` to equal this facet's `domain` before `executed` is set or liquidity is sent. The storage layout and the `execute` signature are unchanged. This is the check Connext shipped ([bc241f8](https://github.com/connext/nxtp/commit/bc241f8d9ca5ca7d9598c7b40affa9a416580cc6)).

```diff
-    /// BridgeFacet.execute. Domain is not compared to params.destinationDomain.
+    /// BridgeFacet.execute. Only the destination domain may pay this facet's liquidity.
     function execute(ExecuteArgs calldata _args) external {
+        require(_args.params.destinationDomain == domain, "domain");
         (uint32 tokenDomain, bytes32 tokenId) = registry.getTokenId(_args.local);
         bytes32 transferId = _calculateTransferId(_args, tokenId, tokenDomain);
         require(_args.routerSignatures[0] == transferId, "router sig");
         require(!executed[transferId], "replayed");
         executed[transferId] = true;
         seenDomain = domain;
-        // @> VULN: s.domain is not checked against CallParams.destinationDomain
         require(usdc.transfer(_args.params.recipient, _args.amount), "pay");
         paidOut += _args.amount;
     }
```

**Why it stops the exploit.** `run()` still calls Optimism, whose `domain` is 10, and that call passes. It then calls Polygon with the same signature and destination domain 10. Polygon's `domain` is 137, so the new require reverts with `domain` before that facet marks the id spent or transfers USDC. The revert unwinds `run()`, so the Optimism payout rolls back too. The recipient's USDC balance is 0 and each facet still holds 1000 USDC.

**Provenance.** Commit bc241f8 inserts `if (_args.params.destinationDomain != s.domain) revert BridgeFacet__execute_wrongDomain();` in `_executeSanityChecks`. The sponsor rejected the report's sequencer-signature recommendation and confirmed this comparison. This model has no custom errors, so the comparison is `require(..., "domain")`. `BridgeFacetFixed`, already used by the control test, is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ.sol](patch/src/test/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ.sol). [test/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ_patch.sol](test/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ_patch.sol) runs the same `Exploit` against it.

```bash
cd 25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_same_transfer_pays_both_domains` (control, original code) | PASS: recipient balance 2000 USDC, each facet `paidOut` 1000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `domain`; recipient USDC 0; each facet still holds 1000 USDC; both `paidOut` values stay 0 |
| `test_patched_destinationPaysOnce` (functionality) | PASS: the destination domain pays 1000 USDC once; a repeat reverts `replayed`; the other domain reverts `domain` and keeps its 1000 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed facet. "Go to the fix" stops on Polygon's domain check, which reverts with `domain`.

## How to reproduce

```bash
cd 25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ_exp
forge test -vv
```

`test_same_transfer_pays_both_domains` asserts a 2000 USDC balance and a 1000 payout on each facet. `test_control_domain_check_pays_only_destination` asserts Polygon reverts and the recipient receives only 1000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/25135-h-06-malicious-relayer-can-replay-execute-calldata-on-differ.md
- Contest: https://code4rena.com/reports/2022-06-connext
