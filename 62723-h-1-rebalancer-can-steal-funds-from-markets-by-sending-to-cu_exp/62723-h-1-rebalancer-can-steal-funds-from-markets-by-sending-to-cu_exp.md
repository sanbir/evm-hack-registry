# Malda: A semi-trusted rebalancer forwards the operator-supplied

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu.md -->

## Root cause

A semi-trusted rebalancer forwards the operator-supplied, unchecked params.receiver to Everclear's newIntent, so 1000e18 of market funds extracted for cross-chain rebalancing are delivered to the attacker's own address instead of the destination market.

```solidity
        SafeApprove.safeApprove(params.inputAsset, address(everclearFeeAdapter), params.amount);
        (bytes32 id,) = everclearFeeAdapter.newIntent(
            params.destinations,
            params.receiver, // @> attacker-controlled receiver forwarded UNCHECKED — market funds routed to the rebalancer's own address
            params.inputAsset,
            params.outputAsset,
```

## Why it's exploitable here

A semi-trusted rebalancer forwards the operator-supplied, unchecked params.receiver to Everclear's newIntent, so 1000e18 of market funds extracted for cross-chain rebalancing are delivered to the attacker's own address instead of the destination market.

## Attack path

```mermaid
flowchart TD
  S0["Safe-approve return check"]
  S1["Bytes helper returns buffer"]
  S2["Destination chain id param"]
  S3["Rebalancing return event"]
  S4["Match requested destination"]
  H["A semi-trusted rebalancer forwards the operator-supplied, unchecked pa"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L95** — Safe-approve return check: Setup: safe-approve helper verifies the token approval call succeeded before proceeding.
2. **L141** — Bytes helper returns buffer: Setup: low-level bytes-concat helper returns the assembled buffer used to build the intent message.
3. **L240** — Destination chain id param: Setup: the target chain id for the cross-chain rebalance is passed in as `_dstChainId`.
4. **L273** — Rebalancing return event: Setup: event declaration logging funds returned to a market during rebalancing.
5. **L313** — Match requested destination: Locates the entry in the operator-supplied params matching the requested destination chain.
6. **L329** — Unvalidated receiver forwarded: Root cause: forwards `params.receiver` to `newIntent` unchecked, so extracted market funds go to the attacker's address instead of the destination market.
7. **L342** — Decode intent payload: Setup: helper that decodes an intent message back into `IntentParams`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A semi-trusted rebalancer forwards the operator-supplied, unchecked params.receiver to Everclear's newIntent, so 1000e18 of market funds ext**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Require the Everclear intent's receiver to be the destination market.** `sendMsg` now checks,
right after the amount check, that the decoded `params.receiver` is the `_market` being
rebalanced, and reverts with the existing `BaseBridge_AddressNotValid` error otherwise. No
storage, interface or other logic changes. This is the fix Malda shipped
([malda-lending PR #103](https://github.com/malda-protocol/malda-lending/pull/103)).

```diff
         require(params.inputAsset == _token, Everclear_TokenMismatch());
         require(_extractedAmount >= params.amount, BaseBridge_AmountMismatch());
+
+        require(address(uint160(uint256(params.receiver))) == _market, BaseBridge_AddressNotValid());
 
         uint256 destinationsLength = params.destinations.length;
```

**Why it stops the exploit.** The attack relies on the rebalancer choosing the intent's
`receiver` freely: it sets it to its own address `0x1111…1111` while calling `sendMsg` for the
market `0x…0A4e70`. With the fix that mismatch reverts with `BaseBridge_AddressNotValid` before
the bridge approves the fee adapter or calls `newIntent`, so the attacker receives 0 and the
bridge keeps all 1000e18 of the extracted market funds. A rebalance whose receiver is the market
works as before.

**Provenance.** The finding recommends checking that `params.receiver` is a valid market on the
destination chain; Malda's PR #103 (merge commit `cf6450c`) adds the single `require` above, and
the patch applies it verbatim. The shipped fix rejects a mismatched receiver; it does not
overwrite it, unlike the `EverclearBridgeFixed` control contract in the PoC file, which sets
`params.receiver = _market` instead (both keep the funds away from the attacker).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu.sol](patch/src/test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu.sol);
[test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu_patch.sol](test/62723-h-1-rebalancer-can-steal-funds-from-markets-by-sending-to-cu_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rebalancerRoutesMarketFundsToAttacker` (control, original code) | PASS: attacker receives 1000e18, market 0, bridge drained |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BaseBridge_AddressNotValid`; attacker 0, bridge keeps 1000e18, no approval to the fee adapter |
| `test_patched_rebalanceToMarketStillWorks` (functionality) | PASS: receiver = market, the market receives 1000e18 |
| `test_patched_excessReturnedToMarket` (functionality) | PASS: 400e18 excess returned directly, 600e18 via the intent; the market holds 1000e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the receiver check that now reverts.
