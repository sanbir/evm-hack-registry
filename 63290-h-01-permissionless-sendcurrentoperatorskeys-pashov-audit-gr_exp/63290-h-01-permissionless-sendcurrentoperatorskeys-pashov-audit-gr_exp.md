# Tanssi: permissionless `sendCurrentOperatorsKeys()` spams the bridge for free

> **Vulnerability classes:** vuln/access-control · vuln/dos/griefing
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the permissionless `sendCurrentOperatorsKeys()` (and the zero-cost outbound ticket) are reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Tanssi-security-review_2025-04-30.md -->

## Root cause

`Middleware.sendCurrentOperatorsKeys()` is declared `external` with **no access-control modifier**, so any external actor can call it. It forwards to `Gateway.sendOperatorsData()` (whose `onlyMiddleware` guard is satisfied because the Middleware itself is the caller), which submits an outbound bridge message and increments the channel's outbound nonce — and because the ticket is built with `ticket.costs = Costs(0, 0)`, every such message is fee-less. The vulnerable function, reproduced verbatim:

```solidity
// Middleware.sol
@>  function sendCurrentOperatorsKeys() external returns (bytes32[] memory sortedKeys) {
        address gateway = getGateway();
        if (gateway == address(0)) {
            revert Middleware__GatewayNotSet();
        }

        uint48 epoch = getCurrentEpoch();
        sortedKeys = IOBaseMiddlewareReader(address(this)).sortOperatorsByPower(epoch);
        IOGateway(gateway).sendOperatorsData(sortedKeys, epoch);
    }
```

The ticket that the forwarded call encodes is fee-less by construction (also verbatim from the finding), which is what makes the permissionless spam free:

```solidity
        // TODO For now mock it to 0
@>        ticket.costs = Costs(0, 0);
```

## Why it's exploitable here

1. The attacker is an ordinary account holding no role and is **not** the Middleware.
2. It calls `sendCurrentOperatorsKeys()` directly. The `onlyMiddleware` guard on `sendOperatorsData()` passes because the Middleware itself makes the internal call — the missing guard is on the entry point, not the downstream call.
3. Each call builds a zero-cost ticket (`Costs(0, 0)`) and submits it to the primary governance channel, incrementing `outboundNonce` by 1 — no `msg.value` required.
4. Looping 100 times forces 100 fee-less outbound messages, inflating the channel nonce by 100 and flooding the bridge relayers with work they must process — griefing / resource exhaustion / DoS of the bridge infrastructure.

## Attack path

```mermaid
flowchart TD
  S0["Permissionless sendCurrentOperatorsKeys entry"]
  S1["Marker token reference held"]
  S2["Spam count fixed at 100"]
  S3["Nonce-inflation counter declared"]
  S4["Exploit constructor wires contracts"]
  H["100 fee-less messages inflate channel nonce +100 — relayer DoS"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L182** — Permissionless sendCurrentOperatorsKeys entry: Root cause: sendCurrentOperatorsKeys() is external with no role or owner check, so any actor can trigger a fee-less outbound bridge message.
2. **L202** — Marker token reference held: Setup: the exploit keeps a handle to the GRIEF marker token, which mints one unit per outbound message the attacker forces.
3. **L207** — Spam count fixed at 100: Setup: SPAM_COUNT pins the attacker to 100 free unauthorized outbound messages, proving the griefing works at scale.
4. **L210** — Nonce-inflation counter declared: Setup: nonceInflation will record how far the attacker pushes the channel's outbound nonce, the finite bridge resource.
5. **L213** — Exploit constructor wires contracts: Setup: the unprivileged exploit contract's constructor begins wiring the marker, gateway, and vulnerable middleware together.
6. **L214** — Marker token deployed: Setup: deploys the MiniToken marker so each forced outbound message can mint one griefing unit to the sink address.

## Fix

**Rate-limit sendCurrentOperatorsKeys() to one message per 50 blocks.** `sendCurrentOperatorsKeys()`
stays permissionless, but it records the block of its last message in a new `lastExecutionBlock`
variable and, until `MIN_INTERVAL_TO_SEND_OPERATOR_KEYS` (50) blocks have passed, returns empty
keys without calling the Gateway. The new variable is appended after the last state variable;
the interface, the Gateway and the fee-less ticket are unchanged. This is the fix Tanssi shipped
([commit bd4252a](https://github.com/moondance-labs/tanssi-symbiotic/commit/bd4252afdef8), on
top of [ca1374b](https://github.com/moondance-labs/tanssi-symbiotic/commit/ca1374b6ae85)).

```diff
     address internal gateway;
     uint48 internal currentEpoch;
     bytes32[] internal operatorKeys; // faithful stand-in for the operator set
+    uint256 internal lastExecutionBlock; // FIX: block of the last operator-keys message (new slot, appended)
+    uint256 public constant MIN_INTERVAL_TO_SEND_OPERATOR_KEYS = 50; // FIX: 50 blocks of ~12 seconds each ≈ 10 minutes
 
     error Middleware__GatewayNotSet();
 
@@
     function sendCurrentOperatorsKeys() external returns (bytes32[] memory sortedKeys) { // @> VULN: permissionless — no role/owner check, anyone can trigger a fee-less outbound bridge message
+        if (block.number < lastExecutionBlock + MIN_INTERVAL_TO_SEND_OPERATOR_KEYS) { // FIX: at most one message per 50 blocks
+            return sortedKeys;
+        }
+
         address gateway = getGateway();
         if (gateway == address(0)) {
             revert Middleware__GatewayNotSet();
         }
 
+        lastExecutionBlock = block.number; // FIX: start the cooldown
         uint48 epoch = getCurrentEpoch();
         sortedKeys = IOBaseMiddlewareReader(address(this)).sortOperatorsByPower(epoch);
         IOGateway(gateway).sendOperatorsData(sortedKeys, epoch);
```

**Why it stops the exploit.** The attack is 100 back-to-back calls in one transaction, each meant
to push one fee-less outbound message. With the fix only the first call sends: it sets
`lastExecutionBlock` to the current block, and calls 2 to 100 hit the early return, so the
outbound nonce grows by 1 instead of 100. The exploit's own check
`require(nonceInflation == 100)` then reverts with `outbound nonce not inflated by spam` and the
run is rolled back: no message, nonce 0, 0 GRIEF at the sink. Without that check, the same 100
calls send exactly 1 message, and any caller can force at most one message per 50-block window.

**Provenance.** Pashov recommended a role (e.g. `FORWARDER_ROLE`), an epoch-based rate limit or a
small fee. Tanssi chose a block-based rate limit: [ca1374b](https://github.com/moondance-labs/tanssi-symbiotic/commit/ca1374b6ae85)
added `lastExecutionBlock` and a 50-block interval that reverted with `Middleware__CallTooFrequent`,
5d57302 renamed the constant to `MIN_INTERVAL_TO_SEND_OPERATOR_KEYS`, and
[bd4252a](https://github.com/moondance-labs/tanssi-symbiotic/commit/bd4252afdef8) replaced the
revert with an early return of empty keys, which is the code on `main`. The patch applies that
final version verbatim. The real contract keeps `lastExecutionBlock` in its ERC-7201 storage
struct; the PoC's `Middleware` uses plain state variables, so the variable is appended after the
last one. Like the real fix, the patch leaves the zero-cost ticket (`Costs(0, 0)`) as is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr.sol](patch/src/test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr.sol);
[test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr_patch.sol](test/63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr_patch.sol)
runs the same `Exploit` against it at the Playground's block (18,357,507).

```bash
cd 63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_permissionlessOutboundSpam_griefsBridge` (control, original code) | PASS: 100 free outbound messages forced, outbound nonce +100, 100 GRIEF at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `outbound nonce not inflated by spam`; nonce 0, 0 GRIEF; the same 100 calls without the check send 1 message (nonce +1) |
| `test_patched_sendsKeysOncePerInterval` (functionality) | PASS: the first call sends the 3 operator keys, a call 49 blocks later sends nothing, a call 50 blocks later sends again |
| `test_patched_gatewayStillMiddlewareOnly` (functionality) | PASS: the Gateway still rejects `sendOperatorsData` from anyone but the Middleware |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Middleware. "Go to the fix" stops on the cooldown check of the
second call, which returns without sending a message.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 63290-h-01-permissionless-sendcurrentoperatorskeys-pashov-audit-gr_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **an unprivileged caller forces 100 fee-less outbound bridge messages, inflating the channel's outbound nonce by 100 and minting 100 griefing units to the sink**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
