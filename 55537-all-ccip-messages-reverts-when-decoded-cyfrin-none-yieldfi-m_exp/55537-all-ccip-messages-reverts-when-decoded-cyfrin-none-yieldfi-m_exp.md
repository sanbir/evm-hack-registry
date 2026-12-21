# YieldFi CCIP: every inbound message reverts when decoded (`uint32` vs `uint64` chain selector)

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.md -->
<!-- date: 2025-04 -->

**Protocol:** YieldFi (v2.0) · **Auditor:** Cyfrin (Immeas) · **Severity:** High
**AuditVault:** [#55537](https://github.com/Auditware/AuditVault/blob/main/findings/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.md) · **Report:** [Cyfrin YieldFi v2.0](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports_md/2025-04-24-cyfrin-yieldfi-v2.0.md)
**Vulnerable source:** `contracts/libs/Codec.sol` — `decodeBridgeSendPayload` · driven by `contracts/bridge/ccip/BridgeCCIP.sol` — `_ccipReceive`
**Fix commit:** `14fc17a` (`dstId` changed to `uint64`)

## Provenance

The audited repo `YieldFiLabs/contracts@40caad6c` was **deleted** (no fork, no
mirror, Wayback returns 404). The exploit path here uses only real YieldFi
source recovered from surviving sources:

- `src/yieldfi/Codec.sol`, `Constants.sol`, `Common.sol` — **byte-identical**
  to the public [`YieldFiLabs/smart-contracts`](https://github.com/YieldFiLabs/smart-contracts)
  repo (the vulnerable `uint32 dstId` decode is present there verbatim; only the
  `decodeBridgeSendPayload` parameter is `bytes memory` to match the audited
  `_ccipReceive` call site).
- `src/yieldfi/BridgeCCIP.sol` — the `send` and `_ccipReceive` bodies are
  reproduced **verbatim from the Cyfrin report** (the auditor's own copy of the
  audited source).
- `src/chainlink/*` — the **real** Chainlink CCIP framework
  (`Client`, `CCIPReceiver`, `IRouterClient`) from `smartcontractkit/ccip`.

## Root cause

`BridgeCCIP.send` builds the custom payload with the **`uint64`** destination
chain selector as the first field:

```solidity
bytes memory _encodedMessage =
    abi.encode(_dstChain /*uint64*/, _to, tokens[_yToken][_dstChain], _amount, Constants.BRIDGE_SEND_HASH);
```

On the destination chain, `_ccipReceive` hands the payload to the real
`Codec.decodeBridgeSendPayload`, which decodes that first field into a
**`uint32`**:

```solidity
(uint32 dstId, address to, address token, uint256 amount, bytes32 trxnType) =
    abi.decode(_data, (uint32, address, address, uint256, bytes32));
```

Every Chainlink CCIP chain selector is a `uint64` far above `uint32.max`
(Ethereum = `5009297550715157269`). `abi.decode` validates the high bits of the
32-byte word and **reverts** when they are non-zero. So *every* inbound CCIP
message reverts on this first statement, before any handling. `BridgeCCIP` is
not upgradeable and CCIP messages cannot be retried → **permanent cross-chain
liveness break**; bridged tokens are locked/burned on the source with nothing
released on the destination.

```mermaid
flowchart TD
    A["Source chain: user calls BridgeCCIP.send(dstChain=uint64 selector)"] --> B["abi.encode(uint64 dstChain, to, token, amount, hash)"]
    B --> C["CCIP router relays message"]
    C --> D["Dest chain: BridgeCCIP._ccipReceive"]
    D --> E["Codec.decodeBridgeSendPayload: abi.decode(..., (uint32 dstId, ...))"]
    E --> F["High bits set (selector > uint32.max) -> REVERT"]
    F --> G["Message not retryable, contract not upgradeable -> funds stuck"]
```

## Reproduction

`test/…_exp.sol` (registry, `[PASS]`):

- **`test_everyCcipMessageRevertsOnDecode`** — a user bridges via the real
  `BridgeCCIP.send` (packing the `uint64` Base selector); a router double relays
  the exact bytes to the destination bridge; the real `_ccipReceive` **reverts**
  while decoding. The message can never be processed.
- **`test_codec_control_uint32_vs_uint64_selector`** — the same well-formed
  payload decodes cleanly through the real `Codec` when `dstId` is within
  `uint32` range, and reverts for the real Ethereum selector — isolating the
  mechanism as the `uint64 → uint32` truncation, not a malformed payload.

```bash
_shared/run-poc/run_poc.sh 55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m_exp -vvvvv
```

## Fix

**Decode the CCIP chain selector as uint64.** `BridgeSendPayload.dstId` and the
`abi.decode` of the first payload field change from `uint32` to `uint64`. That is
the only change: the storage layout, the interface and the later length, hash,
address and amount checks are as before. This is the fix YieldFi shipped
(commit `14fc17a`) and Cyfrin verified.

```diff
 struct BridgeSendPayload {
-    uint32 dstId; // @audit BUG: Chainlink selectors are uint64 and exceed uint32.max
+    uint64 dstId; // FIX: Chainlink selectors are uint64
     address to;
     address token;
     uint256 amount;
     bytes32 trxnType;
 }
@@
     function decodeBridgeSendPayload(bytes memory _data) internal view returns (BridgeSendPayload memory) {
         if (_data.length != DATA_LENGTH) revert WrongDataLength();
-        // @audit reverts here: a uint64 chain selector has bits above bit 32, so
-        // abi.decode into uint32 fails the high-bit validation.
-        (uint32 dstId, address to, address token, uint256 amount, bytes32 trxnType) =
-            abi.decode(_data, (uint32, address, address, uint256, bytes32));
+        // FIX: a uint64 chain selector has bits above bit 32, so
+        // abi.decode into uint64 keeps those high bits.
+        (uint64 dstId, address to, address token, uint256 amount, bytes32 trxnType) =
+            abi.decode(_data, (uint64, address, address, uint256, bytes32));
         if (trxnType != Constants.BRIDGE_SEND_HASH) revert WrongData();
         if (dstId == 0) revert WrongData();
```

**Why it stops the exploit.** The inbound payload's first field is Ethereum's
CCIP selector `5009297550715157269`. `abi.decode` into `uint32` reverts on that
word's high bits, so `_ccipReceive` never reaches `processedMessages`. With
`uint64`, the same word decodes to `5009297550715157269`, the later checks pass,
and the message is marked processed. The run's check that the message is still
un-processable (`require(messageBricked)`) reverts with
`harm: CCIP message should be un-processable`, and the whole run is rolled back.
A fresh delivery of the same payload then sets `processedMessages`.

**Provenance.** Cyfrin recommended changing `dstId` to `uint64`. The
[AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.md)
records YieldFi's fix in commit `14fc17a` and Cyfrin's retest: `dstId` is now a
`uint64` in `Codec.BridgeSendPayload`. The audited `YieldFiLabs/contracts` repo
and that commit URL now return 404. Cyfrin's
[public summary](https://github.com/Cyfrin/cyfrin-audit-reports/blob/main/reports/2025-04-24-cyfrin-yieldfi-v2.0.pdf)
marks the single High as resolved. The patch applies that type change to this
PoC's `Codec`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.sol](patch/src/test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m.sol);
[test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m_patch.sol](test/55537-all-ccip-messages-reverts-when-decoded-cyfrin-none-yieldfi-m_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_everyCcipMessageRevertsOnDecode` (control, original code) | PASS: destination delivery reverts while decoding selector `15971525489660198786` |
| `test_codec_control_uint32_vs_uint64_selector` (control, original Codec) | PASS: selector `12345` decodes; Ethereum selector `5009297550715157269` reverts |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: CCIP message should be un-processable`; after the rollback a fresh delivery marks the message processed; decoded `dstId` is `5009297550715157269` |
| `test_patched_uint64SelectorIsProcessed` (functionality) | PASS: Ethereum selector decodes in full, selector `12345` still decodes, a replay reverts with `processed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed decoder. "Go to the fix" stops on the `abi.decode` that now reads the
selector as `uint64`.
