# [H-02] Canto asD — permissionless `lzCompose` lets anyone steal a bridged composed-message transfer

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.md -->

Canto's `ASDRouter` receives USDC-style LayerZero OFTs and, via a **composed
message**, swaps them to `$NOTE`, mints `asD`, and forwards the `asD` to the
user. LayerZero V2 delivers a composed message in **two separate transactions**
on the destination chain:

1. **Receive** — the LayerZero endpoint transfers the OFT to `ASDRouter`.
2. **Compose** — an *executor* permissionlessly calls
   [`ASDRouter.lzCompose(...)`](https://github.com/code-423n4/2024-03-canto/blob/1516028017a34ccfb4b0b19f5c5f17f5fa4cad42/contracts/asd/asdRouter.sol#L61-L111)
   to run the swap/mint/forward logic.

Because step 2 is a **later, separate, permissionless** transaction, the OFT is
already sitting in the router when anyone may call `lzCompose`. `lzCompose` has
**no `msg.sender` restriction** and **never binds the composed payload to
`composeFrom`** (the original sender). An attacker who watches the router for a
freshly delivered OFT can craft their own composed message — setting
`_dstReceiver` to themselves — and call `lzCompose` **before** the honest
executor, redirecting the resulting `asD` to their own address. The victim's
bridged value is stolen outright.

## Root cause

```solidity
// contracts/asd/asdRouter.sol  (audited commit)
function lzCompose(address _from, bytes32 _guid, bytes calldata _message, address _executor, bytes calldata _extraData) external payable {
    // ^ no access control; anyone may call, and the OFT is already in the router.
    (, , uint256 amountLD, bytes32 composeFrom, bytes memory composeMsg) = _decodeOFTComposeMsg(_message);
    // composeFrom (the real sender) is decoded but NEVER used to authorize the receiver.
    OftComposeMessage memory payload = abi.decode(composeMsg, (OftComposeMessage));
    ...
    _sendASD(_guid, payload, amountNote);   // sends asD to payload._dstReceiver — attacker-chosen
}

function _sendASD(bytes32 _guid, OftComposeMessage memory _payload, uint _amount) internal {
    if (_payload._dstLzEid == cantoLzEID) {
        ASDOFT(_payload._cantoAsdAddress).transfer(_payload._dstReceiver, _amount); // L140
    } ...
}
```

`_dstReceiver` comes from the caller-supplied payload and is trusted verbatim.

## PoC — real audited contracts, local deploy

The PoC deploys the **unmodified audited sources** — `ASDRouter`, `ASDUSDC`, and
the `asD` LayerZero **OFT** (`ASDOFT`, extending `@layerzerolabs/lz-evm-oapp-v2`
`OFT` → `OFTCore` → `OApp`) — vendored from the audited commit under
`src/canto/`. Only genuinely external systems are doubled: the LayerZero
endpoint (its cross-chain messaging is irrelevant here — the real `lzCompose`
handling runs unchanged), the Ambient DEX, the Compound `cNOTE` market, and the
source-chain USDC OFT token.

Flow reproduced with concrete numbers (`AMOUNT = 100e18`):

1. **Tx 1 (receive):** LayerZero has delivered `100` USDC-OFT to the router.
2. **Tx 2 (compose):** the attacker calls `lzCompose` with a payload whose
   `_dstReceiver = attacker`. The router:
   - deposits the 100 USDC-OFT into `ASDUSDC` → 100 `asdUSDC` (real),
   - swaps `asdUSDC` → 100 `$NOTE` (Ambient double),
   - `ASDOFT.mint(100)` — pulls `$NOTE`, mints via `cNOTE`, mints 100 `asD` to the router (real),
   - `ASDOFT.transfer(attacker, 100)` — **the theft** (real).

**Asserted harm:** attacker `asD` balance `0 → 100e18`; victim `asD` balance `0`;
router's delivered OFT fully consumed (`100e18 → 0`). The honest user receives
nothing.

```mermaid
sequenceDiagram
    participant LZ as LayerZero Endpoint
    participant R as ASDRouter (real)
    participant A as Attacker
    participant ASD as asD OFT (real)
    LZ->>R: Tx1 receive — deliver 100 USDC-OFT
    Note over R,A: OFT now sits in the router#59; compose is a separate, permissionless tx
    A->>R: Tx2 lzCompose(_dstReceiver = Attacker)<br/>no caller check, composeFrom ignored
    R->>R: deposit -> swap -> mint 100 asD
    R->>ASD: transfer(Attacker, 100 asD)
    ASD-->>A: 100 asD stolen (victim gets 0)
```

## Reproduce

```bash
_shared/run-poc/run_poc.sh 32130-h-02-dual-transaction-nature-of-composed-message-transfer-al_exp -vvvvv
```

Expected: `[PASS] test_attackerFrontRunsComposedMessageAndStealsFunds`.

## Mitigation

Restrict `lzCompose` to trusted/whitelisted executors, or redesign to implement
`_lzReceive` directly (an `OApp`) so no separate composed transaction — and thus
no front-runnable window — exists. At minimum, bind the composed payload's
receiver to the authenticated `composeFrom`.

## Fix

**Accept lzCompose only from the LayerZero endpoint.** `ASDRouter` gets one new state
variable, `cantoLzEndpoint` (appended after `asdUSDC`, so no existing slot moves), set from a
new constructor argument, and `lzCompose` now starts with an endpoint-only `require`. Nothing
else in the router changes; the composed-message handling, refunds and the external interface
of `lzCompose` are as before. This is the fix Canto shipped
([Plex-Engineer/ASD-V2#4](https://github.com/Plex-Engineer/ASD-V2/pull/4)).

```diff
     // asdUSDC contract for swapping to $NOTE
     address public asdUSDC;
+    address public cantoLzEndpoint;
 
-    constructor(address _noteAddress, uint32 _cantoLzEID, address _crocSwapAddress, address _crocImpactAddress, address _asdUSDCAddress) {
+    constructor(address _noteAddress, uint32 _cantoLzEID, address _crocSwapAddress, address _crocImpactAddress, address _asdUSDCAddress, address _cantoLzEndpoint) {
         noteAddress = _noteAddress;
         cantoLzEID = _cantoLzEID;
         crocSwapAddress = _crocSwapAddress;
         crocImpactAddress = _crocImpactAddress;
         asdUSDC = _asdUSDCAddress;
+        cantoLzEndpoint = _cantoLzEndpoint;
     }
 
     function lzCompose(address _from, bytes32 _guid, bytes calldata _message, address _executor, bytes calldata _extraData) external payable {
+        // only time this function will revert if the caller is incorrect (only lz endpoint can call this)
+        require(msg.sender == cantoLzEndpoint, "ASDROUTER: only lz endpoint");
         /* log event */
         emit LZReceived(_guid, _from, _message, _executor, _extraData, msg.value);
```

In the PoC the exploit contract also plays Canto's deployer, so the patched synthetic file passes
the endpoint it already deploys (and already gives to the asD OFT) to the router:

```diff
         router = new ASDRouterView( // nonce 9 (REAL asdRouter.sol, vulnerable)
             address(note),
             CANTO_EID,
             address(crocSwap),
             address(crocImpact),
-            address(asdUSDC)
+            address(asdUSDC), address(lz) // FIX: the router trusts only the LayerZero endpoint
         );
```

**Why it stops the exploit.** The theft needs a forged `lzCompose` call that runs before the
executor's, while the victim's 100 USDC OFT already sits in the router. LayerZero V2 delivers a
composed message through its endpoint (`EndpointV2.lzCompose` calls the composer after checking
that the OFT queued exactly that message), so only the endpoint should ever call the router.
With the check, the attacker's call reverts with `ASDROUTER: only lz endpoint` before anything is
decoded: no `asdUSDC` deposit, no swap, no asD minted, and the 100 USDC OFT stays in the router
until the endpoint delivers the real message, whose `_dstReceiver` the attacker cannot change.

**Provenance.** The three lines are taken verbatim from Canto's PR, merged after the sponsor
confirmed the finding (code-423n4/2024-03-canto-findings#5). Two differences: the PR declares
`cantoLzEndpoint` between `cantoLzEID` and `asdUSDC`, which would push `asdUSDC` into a new slot,
so the patch appends it after `asdUSDC` instead; and the patched copy of the router re-points its
three relative imports (`./asdOFT.sol`, `./asdUSDC.sol`, `../ambient/CrocInterfaces.sol`) at the
unchanged originals so it compiles from `patch/src` (as do the three matching imports in the
patched synthetic file); those lines change no code. The audit's first recommendation
("restrict `lzCompose` to trusted executors") would not be enough on its own, because executors
call the endpoint, not the composer; the endpoint check is what the protocol shipped.

**Verified with Foundry.** The patched router is
[patch/src/src/canto/contracts/asd/asdRouter.sol](patch/src/src/canto/contracts/asd/asdRouter.sol),
the patched synthetic file
[patch/src/test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.sol](patch/src/test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.sol),
and [test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al_patch.sol](test/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al_patch.sol)
runs the same `Exploit` against them.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_attackerFrontRunsComposedMessageAndStealsFunds` (control, original code) | PASS: attacker asD 0 → 100, victim 0, router's 100 USDC OFT consumed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ASDROUTER: only lz endpoint`; 0 asD minted, router still holds the victim's 100 USDC OFT |
| `test_patched_directCallFromAnyoneReverts` (attacker EOA calls `lzCompose` directly) | PASS: reverts with `ASDROUTER: only lz endpoint`; attacker gets 0 asD |
| `test_patched_endpointComposeDeliversToReceiver` (honest compose) | PASS: the forged call reverts, then the endpoint's `lzCompose` mints and sends 100 asD to the victim; the router keeps nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the endpoint check that now
reverts; the router's source appears under its patched-copy path
(`patch/src/src/canto/contracts/asd/asdRouter.sol`).

Sources: [AuditVault finding #32130](https://github.com/Auditware/AuditVault/blob/main/findings/32130-h-02-dual-transaction-nature-of-composed-message-transfer-al.md) · [Canto @ `1516028`](https://github.com/code-423n4/2024-03-canto/blob/1516028017a34ccfb4b0b19f5c5f17f5fa4cad42/contracts/asd/asdRouter.sol#L61-L111) · [Code4rena report](https://code4rena.com/reports/2024-03-canto) · fix PR: [Plex-Engineer/ASD-V2#4](https://github.com/Plex-Engineer/ASD-V2/pull/4).
