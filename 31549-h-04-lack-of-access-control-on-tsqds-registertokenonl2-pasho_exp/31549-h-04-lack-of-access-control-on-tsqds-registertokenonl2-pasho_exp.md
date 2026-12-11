# Subsquid tSQD — anyone pins the L2 token, and the bridge mints it

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/bridge/missing-validation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.md -->
<!-- date: 2024-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Subsquid |
| **Finding** | Pashov H-04, AuditVault 31549 |
| **Vulnerable code** | `tSQD.registerTokenOnL2` |
| **Harm** | 1000 fake L2 tokens minted to the depositor. Real tSQD minted: 0. |
| **Chain** | local synthetic |

## TL;DR

`registerTokenOnL2` has no owner check. The first caller chooses `l2CustomTokenAddress`. Arbitrum's custom gateway stores that address in `l1ToL2Token` and reverts if a later call tries a different one. A bridge finalize then `bridgeMint`s the stored token. Here that mint is 1000 units of the attacker's token. The real L2 token stays at 0. Restricting the caller to the owner pins the real token, and the same finalize pays the depositor 1000 real tSQD.

## The vulnerable code

```solidity
require(!shouldRegisterGateway, "ALREADY_REGISTERED");
shouldRegisterGateway = true;

// @> VULN: no onlyOwner. The caller picks the L2 token the bridge will mint.
gateway.registerTokenToL2{value: valueForGateway}(
    l2CustomTokenAddress, maxGasForCustomGateway, gasPriceBid, maxSubmissionCostForCustomGateway, creditBackAddress
);
```

`shouldRegisterGateway` is only a reentrancy flag so `isArbitrumEnabled` can return `0xb1` during the gateway callback. It is not an access check. After the call it is set back to false, but the gateway mapping stays.

## Root cause

The L1 token is the only account the gateway will accept a registration from, because the gateway calls back into `isArbitrumEnabled`. Nothing checks that the account which called `registerTokenOnL2` is the owner. The first successful call wins: `l1ToL2Token` rejects a different address afterwards.

## Preconditions

The gateway's counterpart for tSQD is still unset. The attacker has a token whose `bridgeMint` the gateway is allowed to call. A later inbound bridge message mints the registered L2 token. The cross-chain retryable is collapsed into the same gateway so that mint happens in this block. The registration value is what the gateway stores, not a number invented for the mint.

## Attack walkthrough

1. The attacker calls `registerTokenOnL2` with the fake token.
2. The gateway checks `isArbitrumEnabled() == 0xb1`, sees no existing counterpart, and stores the fake address.
3. The router is pointed at that gateway.
4. `finalizeInboundTransfer` reads `l1ToL2Token[tSQD]` and `bridgeMint`s 1000 of that token to the depositor.
5. The depositor holds 1000 fake tokens. The real L2 token balance is 0.

The control requires `msg.sender == owner`. The attacker's call reverts and nothing is pinned. The owner registers the real token. The same finalize mints 1000 real tSQD to the depositor and the fake balance stays 0.

## Diagrams

```mermaid
flowchart TD
    A["Attacker calls registerTokenOnL2 with a fake L2 token"] --> B["VULN: no owner check"]
    B --> C["Gateway stores l1ToL2Token and will not accept a different address"]
    C --> D["A 1000-token deposit is finalized"]
    D --> E["bridgeMint credits 1000 fake tokens to the depositor"]
    E --> F["Real tSQD minted is 0"]
```

## Impact

The depositor who bridged 1000 tokens receives 1000 units of the attacker's token. The real tSQD supply for that deposit is 0. The legitimate register can no longer replace the counterpart.

## Remediation

Restrict `registerTokenOnL2` to the owner, as the Arbitrum bridge-token design does.

## Fix

**Restrict tSQD.registerTokenOnL2 to the token owner.** `registerTokenOnL2` now starts with
`require(msg.sender == OWNER, "NOT_OWNER")`, where `OWNER` is a constant standing for the
token's admin. Nothing else changes: no storage variable is added (a constant takes no slot), the
constructor and the external interface are the same, and the gateway callback logic is untouched.

```diff
     bool internal shouldRegisterGateway;
     IL1CustomGateway gateway;
     IGatewayRouter2 router;
-
+    address internal constant OWNER = 0x000000000000000000000000000000000000AD01; // FIX: the token admin (multisig)
     constructor(address _gateway, address _router) {
 ...
     ) public payable virtual {
+        require(msg.sender == OWNER, "NOT_OWNER"); // FIX: only the owner may pin the L2 counterpart
         require(!shouldRegisterGateway, "ALREADY_REGISTERED");
         shouldRegisterGateway = true;
 
-        // @> VULN: no onlyOwner. The caller picks the L2 token the bridge will mint.
         gateway.registerTokenToL2{value: valueForGateway}(
             l2CustomTokenAddress, maxGasForCustomGateway, gasPriceBid, maxSubmissionCostForCustomGateway, creditBackAddress
         );
```

**Why it stops the exploit.** The attack needs the first `registerTokenOnL2` call to come from the
attacker, so that the gateway pins the attacker's token in `l1ToL2Token`. With the fix that call
reverts with `NOT_OWNER` before the in-call flag is set or the gateway is called. `l1ToL2Token[tSQD]`
stays empty, the router is not pointed at the gateway, and the depositor is credited 0 fake tokens
instead of 1000. The owner can still register the real L2 token afterwards, and a 1000-token
finalize then mints 1000 real tSQD.

**Provenance.** Pashov's [H-04 recommendation](https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md):
use Ownable and restrict `registerTokenOnL2` to the owner/admin. Subsquid did not ship a code
change for it: `tSQD.sol` at the report's fixes-review commit
[4bcd8ee](https://github.com/subsquid/subsquid-network-contracts/blob/4bcd8ee2f8de17d0877bba876574309fcaf227e1/packages/contracts/src/tSQD.sol)
and the renamed `SQD.sol` on `main` still have a public, unrestricted `registerTokenOnL2`. So the
Remediation section above is the auditor's recommendation, not a shipped fix. One deviation: in
this PoC the `Exploit` contract deploys tSQD itself, so an Ownable owner set to the deployer would
be the attacker, and the tSQD constructor takes no owner argument. The patched tSQD therefore
fixes its admin as a constant instead of `Ownable`'s constructor-set owner. The file's existing
`tSQDFixed` control contract is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.sol](patch/src/test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.sol);
[test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_patch.sol](test/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_patch.sol)
runs the same `Exploit` against it.

```bash
cd 31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fake_l2_token_is_minted` (control, original code) | PASS: fake token pinned, 1000 fake tokens credited, real tSQD 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NOT_OWNER`; nothing pinned, 0 fake tokens, a finalize reverts `NO_L2_TOKEN` |
| `test_patched_ownerRegistersRealToken` (functionality) | PASS: the owner pins the real L2 token, the finalize mints 1000 real tSQD, a later attacker call still reverts `NOT_OWNER` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed tSQD. "Go to the fix" stops on the owner check that rejects the
attacker's registration.

## How to reproduce

```bash
cd 31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31549-h-04-lack-of-access-control-on-tsqds-registertokenonl2-pasho.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Subsquid-security-review.md
- Reviewed tree: https://github.com/subsquid/subsquid-network-contracts/blob/3545236f5b34076820fe747eb607a16d8b664a08/packages/contracts/src/tSQD.sol
- Gateway store: https://github.com/OffchainLabs/token-bridge-contracts/blob/master/contracts/tokenbridge/ethereum/gateway/L1CustomGateway.sol
- L2 mint: https://github.com/OffchainLabs/token-bridge-contracts/blob/master/contracts/tokenbridge/arbitrum/gateway/L2CustomGateway.sol
