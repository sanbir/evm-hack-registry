# YieldFi CCIP: missing source validation lets an untrusted chain drive privileged mint/unlock

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no.md -->
<!-- date: 2025-04 -->

**Protocol:** YieldFi (v2.0) · **Auditor:** Cyfrin (Immeas) · **Severity:** Critical/High
**AuditVault:** [#55536](https://github.com/Auditware/AuditVault/blob/main/findings/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no.md) · **Report:** [Cyfrin YieldFi v2.0](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports_md/2025-04-24-cyfrin-yieldfi-v2.0.md)
**Vulnerable source:** `contracts/bridge/ccip/BridgeCCIP.sol` — `_ccipReceive` (L160-L181)
**Fix commit:** `a03341d` (sender/source now verified against trusted peers)

## Provenance

The audited repo `YieldFiLabs/contracts@40caad6c` was **deleted** (no fork, no
mirror, Wayback 404). The exploit path uses only real recovered source:

- `src/yieldfi/BridgeCCIP.sol` — the `_ccipReceive` prefix (decode / dedup /
  `amount` check) is **verbatim from the Cyfrin report**; the report elides the
  token action as `...` and describes it as "the minting or unlocking of
  arbitrary tokens", implemented here as the L1 unlock (a real ERC20 transfer of
  the locked pool to `payload.to`).
- `src/yieldfi/Codec.sol`, `Constants.sol`, `Common.sol` — **byte-identical**
  real YieldFi source from public [`YieldFiLabs/smart-contracts`](https://github.com/YieldFiLabs/smart-contracts).
- `src/chainlink/*` — the **real** Chainlink CCIP framework (`CCIPReceiver`,
  `Client`) from `smartcontractkit/ccip`. `CCIPReceiver` only checks
  `msg.sender == i_ccipRouter`; it does not authenticate the source chain.

## Root cause

`_ccipReceive` acts on the decoded payload without validating **who sent it**:

```solidity
function _ccipReceive(Client.Any2EVMMessage memory any2EvmMessage) internal override {
    bytes memory message = abi.decode(any2EvmMessage.data, (bytes));
    BridgeSendPayload memory payload = Codec.decodeBridgeSendPayload(message);
    bytes32 _hash = keccak256(abi.encode(message, any2EvmMessage.messageId));
    require(!processedMessages[_hash], "processed");
    processedMessages[_hash] = true;
    require(payload.amount > 0, "!amount");
    // @audit no check of any2EvmMessage.sourceChainSelector / sender
    // ... mint (L2) / unlock (L1) payload.amount to payload.to
}
```

Chainlink CCIP delivers a message sent from **any** source chain by **any**
sender contract that paid on that chain — the router (`i_ccipRouter`) only
guarantees `msg.sender == router`, which is all `CCIPReceiver.onlyRouter`
enforces. Because `BridgeCCIP` never checks `sourceChainSelector`/`sender`, an
attacker deploys a contract on any CCIP-connected chain, sends a crafted payload,
and the bridge unlocks (L1) or mints (L2) arbitrary tokens to an attacker
address — draining the bridge / minting unbacked tokens.

```mermaid
flowchart TD
    A["Attacker deploys a contract on ANY CCIP chain"] --> B["Sends crafted BridgeSendPayload via CCIP (to=attacker, amount=pool)"]
    B --> C["Real CCIP router delivers to BridgeCCIP.ccipReceive (msg.sender == router OK)"]
    C --> D["_ccipReceive decodes payload"]
    D --> E["No sourceChainSelector / sender validation"]
    E --> F["Unlock/mint payload.amount to attacker -> bridge drained / unbacked mint"]
```

## Reproduction

`test/…_exp.sol` (registry, `[PASS]`):

- **`test_untrustedSourceCanDrainBridge`** — the bridge holds a 1,000-yToken
  locked pool. A forged message arrives from an **untrusted chain + sender**; the
  real `_ccipReceive` processes it and releases the **entire pool** to the
  attacker (`attacker: 0 → 1000`, `bridge: 1000 → 0`).
- **`test_control_fixedBridgeRejectsUntrustedSource`** — with the report's
  recommended `allowedPeers[sourceChainSelector][sender]` gate applied, the
  identical delivery **reverts `"allowed"`** and the pool is intact.

The `dstId` in the forged payload is kept in `uint32` range so decoding succeeds
— this finding is independent of the separate decode bug (#55537).

```bash
_shared/run-poc/run_poc.sh 55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_exp -vvvvv
```

## Fix

**Accept CCIP messages only from an allowed source-chain peer.** `_ccipReceive` now
decodes `any2EvmMessage.sender` and requires
`allowedPeers[any2EvmMessage.sourceChainSelector][sender]` before it marks the
message processed or unlocks tokens. The constructor still takes the router and
the yToken. `allowedPeers` and `owner` are appended storage; `setAllowedPeers` is
limited to the deployer because this reduction has no administrator role. This is
the check YieldFi shipped on `BridgeCCIP`
([verified Base deployment](https://basescan.org/address/0xb3138a82c715cab9ea8247631b653f6e48385c30#code)):
the receive path reverts with `!allowed` unless the source chain and sender are a
registered peer.

```diff
     mapping(bytes32 => bool) public processedMessages;
+    mapping(uint64 => mapping(address => bool)) public allowedPeers;
+    address public owner;
 
     constructor(address _router, address _localYToken) CCIPReceiver(_router) {
         localYToken = _localYToken;
+        owner = msg.sender;
     }
 
+    function setAllowedPeers(uint64 peerChainId, address peer, bool allowed) external {
+        require(msg.sender == owner, "!owner");
+        allowedPeers[peerChainId][peer] = allowed;
+    }
+
     function _ccipReceive(Client.Any2EVMMessage memory any2EvmMessage) internal override {
         bytes memory message = abi.decode(any2EvmMessage.data, (bytes));
         BridgeSendPayload memory payload = Codec.decodeBridgeSendPayload(message);
         bytes32 _hash = keccak256(abi.encode(message, any2EvmMessage.messageId));
         require(!processedMessages[_hash], "processed");
+        address sender = abi.decode(any2EvmMessage.sender, (address));
+        require(allowedPeers[any2EvmMessage.sourceChainSelector][sender], "!allowed");
         processedMessages[_hash] = true;
         require(payload.amount > 0, "!amount");
-        // @audit-issue NO validation of any2EvmMessage.sourceChainSelector / sender
         // audited "..." action: unlock (L1) / mint (L2) to payload.to
         IBridgeToken(localYToken).transfer(payload.to, payload.amount);
     }
```

**Why it stops the exploit.** `run()` still forges a payload paying the attacker
1,000 yUSD and still asks the router double to deliver it from chain `424242` and
sender `0xbaD0…baD0`. `_ccipReceive` now looks up that pair in `allowedPeers`.
Neither value was registered, so the require reverts with `!allowed` before the
unlock. The attacker stays at 0 yUSD and the bridge keeps the 1,000 yUSD pool. A
message from a registered peer still unlocks `payload.amount` to `payload.to`.

**Provenance.** Cyfrin recommended checking `allowedPeers` at the start of
`_ccipReceive` and reverting with `"allowed"`. YieldFi instead kept the decode
and processed-hash require first, then checks the decoded sender and reverts with
`"!allowed"` (the finding cites commit `a03341d`; `YieldFiLabs/contracts` is no
longer available). The same check is in the verified `BridgeCCIP` deployed on
Base at `0xb3138a82c715cab9ea8247631b653f6e48385c30`. The live contract gates
`setAllowedPeers` with `onlyAdmin`; this reduction has no administrator, so the
setter is limited to the constructor deployer.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no.sol](patch/src/test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no.sol);
[test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_patch.sol](test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_patch.sol)
runs the same `Exploit` against it. The control is the PoC's own
[test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_exp.sol](test/55536-missing-source-validation-in-ccip-message-handling-cyfrin-no_exp.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_untrustedSourceCanDrainBridge` (control, original code) | PASS: attacker receives 1,000 yUSD and the bridge pool goes to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `!allowed`; attacker stays at 0 and the bridge keeps 1,000 yUSD |
| `test_patched_trustedPeerUnlocksPool` (functionality) | PASS: a registered peer unlocks 250 yUSD to the recipient; a different sender on that chain still reverts with `!allowed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to
replay the same attack against the fixed bridge. "Go to the fix" stops on the
`allowedPeers` require that reverts with `!allowed`.
