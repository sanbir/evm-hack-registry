# HYPR Exploit — `initialize()` Erases Its Own Lock → Bridge Re-initialized → Fake Messenger Drains the Escrow

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/bridge/message-spoofing

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo
> does not whole-compile, so this PoC was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources:
> [src_L1_L1StandardBridge.sol](sources/L1StandardBridge_E468B4/src_L1_L1StandardBridge.sol),
> [src_universal_StandardBridge.sol](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol),
> [contracts_legacy_L1ChugSplashProxy.sol](sources/L1ChugSplashProxy_40C312/contracts_legacy_L1ChugSplashProxy.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$200,000 — **2,570,000 HYPR** drained from the project's L1 standard bridge |
| **Vulnerable contract** | `L1StandardBridge` proxy (`L1ChugSplashProxy`) — [`0x40C31236B228935b0329eFF066B1AD96e319595e`](https://etherscan.io/address/0x40C31236B228935b0329eFF066B1AD96e319595e#code) |
| **Implementation** | `L1StandardBridge` v1.2.1 — [`0xE468B43b4Ae4D750Cd6a5D7EdACC1A751302c99C`](https://etherscan.io/address/0xE468B43b4Ae4D750Cd6a5D7EdACC1A751302c99C#code) |
| **Token drained** | HYPR (`HyprTokenL1`) — [`0x31aDdA225642a8f4D7e90d4152BE6661ab22a5a2`](https://etherscan.io/address/0x31aDdA225642a8f4D7e90d4152BE6661ab22a5a2) |
| **Attacker EOA** | [`0x3ea6ba6d3415e4dfd380516c799aafa94e420519`](https://etherscan.io/address/0x3ea6ba6d3415e4dfd380516c799aafa94e420519) |
| **Attacker contract** | [`0xba6fa6e8500cd8eeda8ebb9dfbcc554ff4a3eb77`](https://etherscan.io/address/0xba6fa6e8500cd8eeda8ebb9dfbcc554ff4a3eb77) |
| **Attack tx** | [`0x51ce3d9cfc85c1f6a532b908bb2debb16c7569eb8b76effe614016aac6635f65`](https://explorer.phalcon.xyz/tx/eth/0x51ce3d9cfc85c1f6a532b908bb2debb16c7569eb8b76effe614016aac6635f65) |
| **Chain / block / date** | Ethereum mainnet / 18,774,584 / Dec 13, 2023 |
| **Compiler** | Solidity 0.8.15 (Optimism Bedrock bridge) / 0.8.15 (proxy) |
| **Bug class** | Repeatable initializer: a modifier resets the "already initialized" flag on every call, so anyone can replace the bridge's trusted messenger |

---

## TL;DR

HYPR's bridge could be initialized again by anyone, because `initialize()` erased its own "already initialized" flag each time it ran. The attacker called it, named their own contract as the bridge's trusted messenger, and told the bridge to pay out 2,570,000 HYPR.

HYPR ran an Optimism (OP-Stack) `L1StandardBridge` behind a proxy. The bridge **had** been set up correctly: before the attack its `_initialized` value was 2 and its messenger was the real `CrossDomainMessenger`. OpenZeppelin's `reinitializer(2)` should therefore have rejected any further call. But [`initialize`](sources/L1StandardBridge_E468B4/src_L1_L1StandardBridge.sol#L90) also carried a modifier named `clearLegacySlot`, which writes zero to storage slot 0. That is the slot where the flag is kept, and the modifier runs first.

The attacker:

1. **Called `initialize(attacker)`**, pointing the bridge's `messenger` storage slot at their own contract
   ([trace storage change @ slot 3](output.txt#L39): `0xf0e9a593…` → attacker).
2. **Called `finalizeERC20Withdrawal(HYPR, l2Token, bridge, attacker, 2_570_000e18, "")`**. This routes
   into `finalizeBridgeERC20`, which is gated by the
   [`onlyOtherBridge`](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol#L109-L115) modifier:
   `msg.sender == messenger && messenger.xDomainMessageSender() == OTHER_BRIDGE`.
   - `msg.sender == messenger` — the attacker calls *through* their own contract acting as the messenger.
   - `messenger.xDomainMessageSender() == OTHER_BRIDGE` — the attacker's contract simply **returns the
     hard-coded L2 bridge predeploy** `0x4200…0010` from its `xDomainMessageSender()` function.
3. Both checks pass. HYPR is not an OptimismMintable token, so the bridge takes the **`safeTransfer`
   branch** and sends 2,570,000 HYPR straight out of its own balance to the attacker.

Net result: the attacker drained the bridge's entire HYPR balance (2,570,012 → 12 HYPR), ≈ **$200K**, in
two function calls, with no flash loan and no capital.

---

## Background — what the contracts do

This is a stock **Optimism Bedrock bridge stack** that the HYPR project deployed for its own L2:

- **`L1StandardBridge`** ([source](sources/L1StandardBridge_E468B4/src_L1_L1StandardBridge.sol)) is the
  canonical L1 side of an OP-Stack bridge. It escrows L1 ERC-20 deposits and, when a withdrawal is proven
  & finalized on L1, releases the escrowed tokens to the recipient. The release path
  (`finalizeERC20Withdrawal` → `finalizeBridgeERC20`) is supposed to be reachable **only** via a genuine
  cross-domain message from the L2 bridge, relayed by the L1 `CrossDomainMessenger`.
- **`StandardBridge`** (the shared parent,
  [source](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol)) holds the `messenger`
  storage variable and defines the `onlyOtherBridge` authorization modifier.
- **`L1ChugSplashProxy`** ([source](sources/L1ChugSplashProxy_40C312/contracts_legacy_L1ChugSplashProxy.sol))
  is Optimism's legacy proxy: a near-vanilla delegatecall proxy whose only twist is that any call from a
  non-owner is transparently forwarded (delegatecalled) to the implementation
  ([`proxyCallIfNotOwner`](sources/L1ChugSplashProxy_40C312/contracts_legacy_L1ChugSplashProxy.sol#L87-L94)).
- **HYPR (`HyprTokenL1`)** is a plain upgradeable ERC-20 — *not* an `OptimismMintableERC20`. This matters:
  it means the bridge holds a real escrow balance and releases it via `safeTransfer`, rather than minting.

On-chain facts at fork block 18,774,584 (from the trace, and from the fork state in `anvil_state.json`):

| Parameter | Value |
|---|---|
| Bridge `_initialized` (slot 0) **before** | **2**: the proxy was initialized |
| Bridge `_initialized` (slot 0) **after** | **2**: set to 0 and back to 2 inside the call |
| Bridge messenger slot (slot 3) **before** | `0xf0e9a593d3b252511adfb5ea16ebf0a0450b2a11` (the real `CrossDomainMessenger`) |
| Bridge messenger slot (slot 3) **after `initialize`** | `0x7fa9385be102ac3eac297483dd6233d62b3e1496` (the attacker) |
| Bridge HYPR balance **before** | **2,570,012 HYPR** |
| Bridge HYPR balance **after** | **12 HYPR** |
| Attacker HYPR balance **before / after** | 0 → **2,570,000 HYPR** |
| `OTHER_BRIDGE` (immutable) | `0x4200000000000000000000000000000000000010` (L2 standard bridge predeploy) |
| `messenger.xDomainMessageSender()` returned by attacker | `0x4200000000000000000000000000000000000010` |

The trace itself shows that the proxy was not new. `initialize()` changes only one slot, the messenger
([L37-L39](output.txt#L37-L39)). If the flag had been 0 before the call, slot 0 would be listed too, as
`0 → 2`.

---

## The vulnerable code

### 1. `clearLegacySlot` wipes the flag that `reinitializer(2)` is about to check (the root cause)

```solidity
// src/L1/L1StandardBridge.sol
/// @notice Storage slot 0 holds a legacy value on upgraded networks. It is an empty
//          placeholder slot on new networks. Manually set it to 0 so that `Initializable`
//          can use the first storage slot. [...] This should be removed
//          during the next contract upgrade.
modifier clearLegacySlot() {
    assembly {
        sstore(0, 0)              // ← slot 0 is where Initializable keeps _initialized
    }
    _;
}

function initialize(CrossDomainMessenger _messenger) public clearLegacySlot reinitializer(2) {
    __StandardBridge_init({ _messenger: _messenger });
}
```
[src_L1_L1StandardBridge.sol:76-92](sources/L1StandardBridge_E468B4/src_L1_L1StandardBridge.sol#L76-L92)

Modifiers run from left to right. `reinitializer(2)` allows the call only if `_initialized < 2`:

1. `clearLegacySlot` sets slot 0 to zero, so `_initialized` goes from 2 to 0.
2. `reinitializer(2)` checks `0 < 2`, accepts, and sets the flag back to 2.
3. The function body runs with the caller's arguments.

The guard passes on the first call, the second and every one after that. Afterwards the flag reads 2 again,
so nothing looks wrong from outside.

The modifier had a legitimate purpose. On Optimism's own network, slot 0 of this proxy still held a value
from an older version of the bridge, which would have confused `Initializable`. Clearing it once, during
that single upgrade, was the plan. Leaving it in the permanent function made it run for everybody.

`__StandardBridge_init` then writes the caller's address into the trusted messenger slot:

```solidity
// src/universal/StandardBridge.sol
function __StandardBridge_init(CrossDomainMessenger _messenger) internal onlyInitializing {
    messenger = _messenger;     // ← storage slot 3, chosen by the caller
}
```
[src_universal_StandardBridge.sol:125-127](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol#L125-L127)

### 2. The release path trusts the storage-mutable `messenger`

```solidity
// src/universal/StandardBridge.sol
modifier onlyOtherBridge() {
    require(
        msg.sender == address(messenger) && messenger.xDomainMessageSender() == address(OTHER_BRIDGE),
        "StandardBridge: function can only be called from the other bridge"
    );
    _;
}
```
[src_universal_StandardBridge.sol:109-115](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol#L109-L115)

```solidity
function finalizeBridgeERC20(
    address _localToken, address _remoteToken,
    address _from, address _to, uint256 _amount, bytes calldata _extraData
) public onlyOtherBridge {
    if (_isOptimismMintableERC20(_localToken)) {
        ...
        OptimismMintableERC20(_localToken).mint(_to, _amount);
    } else {
        deposits[_localToken][_remoteToken] = deposits[_localToken][_remoteToken] - _amount;
        IERC20(_localToken).safeTransfer(_to, _amount);   // ⚠️ releases escrowed HYPR to attacker
    }
    _emitERC20BridgeFinalized(_localToken, _remoteToken, _from, _to, _amount, _extraData);
}
```
[src_universal_StandardBridge.sol:261-287](sources/L1StandardBridge_E468B4/src_universal_StandardBridge.sol#L261-L287)

`finalizeERC20Withdrawal` is the thin legacy wrapper the attacker called:

```solidity
function finalizeERC20Withdrawal(
    address _l1Token, address _l2Token, address _from, address _to, uint256 _amount, bytes calldata _extraData
) external {
    finalizeBridgeERC20(_l1Token, _l2Token, _from, _to, _amount, _extraData);
}
```
[src_L1_L1StandardBridge.sol:197-208](sources/L1StandardBridge_E468B4/src_L1_L1StandardBridge.sol#L197-L208)

### 3. The proxy forwards a non-owner's calls straight into the implementation

```solidity
// contracts/legacy/L1ChugSplashProxy.sol
modifier proxyCallIfNotOwner() {
    if (msg.sender == _getOwner() || msg.sender == address(0)) {
        _;
    } else {
        _doProxyCall();   // delegatecall into the bridge implementation
    }
}
```
[contracts_legacy_L1ChugSplashProxy.sol:87-94](sources/L1ChugSplashProxy_40C312/contracts_legacy_L1ChugSplashProxy.sol#L87-L94)

The attacker is not the proxy owner, so both `initialize(...)` and `finalizeERC20Withdrawal(...)` fall
through to `_doProxyCall()` and execute in the proxy's storage context — exactly what the attacker wants.

---

## Root cause — why it was possible

**The initializer resets its own guard.** `clearLegacySlot` zeroes storage slot 0 before `reinitializer(2)`
reads it, and slot 0 is `_initialized`. A function meant to run once can be run by anyone, any number of
times, on a proxy that was deployed and initialized correctly.

Three further facts turn that into a drained bridge:

1. **`initialize` has no caller check.** That is normal for an initializer, because the one-time flag is
   what protects it. Here the flag was the only protection, and it did not work.
2. **The bridge's trust rests on the value `initialize` sets.** `onlyOtherBridge` asks two questions: is the
   caller the `messenger`, and does the `messenger` say the message came from the L2 bridge? Whoever
   controls `messenger` answers both.
3. **The bridge holds real tokens.** HYPR is an ordinary ERC-20, so withdrawals are paid from the bridge's
   own balance.

> In the genuine design, a *real* `CrossDomainMessenger` only sets `xDomainMessageSender` to the L2 sender
> while relaying a *proven* L2→L1 message. With a fake messenger that proof is replaced by the attacker's
> word.

**The fix already existed.** Optimism removed `clearLegacySlot` on 4 October 2023, in commit
[`f4a234c`](https://github.com/ethereum-optimism/optimism/commit/f4a234c29b90f2a86e61fc897db343bda651202c).
HYPR had deployed from the development branch before that and was attacked on 13 December, ten weeks later.

## Preconditions

- The bridge implementation still contains `clearLegacySlot` on a public `initialize()`. Whether the proxy
  has already been initialized makes no difference; this one had.
- The bridge holds an escrow balance of the target token (2,570,012 HYPR).
- HYPR is **not** an `OptimismMintableERC20` (so the bridge releases via `safeTransfer`, not `mint`).
- No capital, flash loan, owner key, or special role is required — the attacker is a plain EOA via a tiny
  contract that implements `xDomainMessageSender()`.

---

## Attack walkthrough (with on-chain numbers from the trace)

All figures are from [output.txt](output.txt). The attacker's contract serves as the fake messenger and
implements `xDomainMessageSender()` to return the L2 predeploy.

| # | Step | Call | Effect (ground-truth) |
|---|------|------|------|
| 0 | **Initial** | — | Bridge is initialized: `_initialized` = 2, `messenger` = `0xf0e9a593…` (real). Bridge holds **2,570,012 HYPR**. Attacker holds 0. |
| 1 | **Re-initialize the bridge** | `ChugSplash.initialize(attacker)` | `proxyCallIfNotOwner` → delegatecall → `clearLegacySlot` sets `_initialized` to 0 → `reinitializer(2)` accepts → `__StandardBridge_init`. Storage **slot 3** changes `0xf0e9a593…` → `0x7fa9385b…` (attacker). `Initialized(version: 2)` emitted. ([trace L33-L41](output.txt#L33-L41)) |
| 2 | **Forge a finalized withdrawal** | `ChugSplash.finalizeERC20Withdrawal(HYPR, l2Token, bridge, attacker, 2_570_000e18, "")` | Routes to `finalizeBridgeERC20`. `onlyOtherBridge` calls `attacker.xDomainMessageSender()` → returns `0x4200…0010` == `OTHER_BRIDGE`. **Check passes.** ([trace L42-L47](output.txt#L42-L47)) |
| 3 | **Escrow released** | (inside step 2) `HYPR.transfer(attacker, 2_570_000e18)` | `Transfer(bridge → attacker, 2.57e24)`. Bridge HYPR balance: 2,570,012 → **12**. Attacker: 0 → **2,570,000**. `ERC20WithdrawalFinalized` + `ERC20BridgeFinalized` emitted. ([trace L56-L65](output.txt#L56-L65)) |
| 4 | **Verify** | `HYPR.balanceOf(attacker)` | **2,570,000 HYPR** (≈ $200K). ([trace L70-L73](output.txt#L70-L73)) |

Note: because HYPR is not Optimism-mintable, the `_isOptimismMintableERC20` probe
`supportsInterface(0x01ffc9a7)` reverts ([trace L48-L55](output.txt#L48-L55)) — the bridge falls into the
`else` (`safeTransfer`) branch, exactly the escrow-drain path.

### Profit / loss accounting

| Party | Asset | Before | After | Delta |
|---|---|---:|---:|---:|
| Bridge `0x40C312…` | HYPR | 2,570,012 | 12 | **−2,570,000** |
| Attacker | HYPR | 0 | 2,570,000 | **+2,570,000** |
| Attacker | Capital spent | — | — | **0** (no loan, no input token) |

The 2,570,000 HYPR ≈ **$200,000** at the contemporaneous HYPR price — the entire bridge escrow, taken for
the cost of two transactions' gas.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract<br/>(also the fake messenger)"
    participant PX as "L1ChugSplashProxy<br/>0x40C312… (bridge proxy)"
    participant IMPL as "L1StandardBridge impl<br/>0xE468B4… (delegatecall)"
    participant H as "HYPR token<br/>0x31aDdA…"

    Note over PX: messenger = 0xf0e9a593… (real CrossDomainMessenger)<br/>bridge holds 2,570,012 HYPR<br/>_initialized = 2 (already initialized)

    rect rgba(255, 178, 55, 0.16)
    Note over A,IMPL: Step 1 — initialize a second time
    A->>PX: initialize(attacker)
    Note over PX: caller != owner ⇒ proxyCallIfNotOwner forwards
    PX->>IMPL: delegatecall initialize(attacker)
    IMPL->>IMPL: clearLegacySlot: sstore(0, 0), so _initialized = 0
    IMPL->>IMPL: reinitializer(2): 0 < 2, accepted
    IMPL->>IMPL: __StandardBridge_init: messenger = attacker
    Note over PX: slot 3: 0xf0e9a593… → attacker<br/>emit Initialized(version: 2)
    end

    rect rgba(255, 55, 85, 0.16)
    Note over A,H: Step 2 — forge a finalized withdrawal
    A->>PX: finalizeERC20Withdrawal(HYPR, l2Token, bridge, attacker, 2.57M, "")
    PX->>IMPL: delegatecall finalizeBridgeERC20(...)
    IMPL->>A: messenger.xDomainMessageSender()  (messenger == attacker)
    A-->>IMPL: 0x4200…0010 (== OTHER_BRIDGE)  ✅ spoof passes
    IMPL->>H: safeTransfer(attacker, 2,570,000 HYPR)
    H-->>A: Transfer(bridge → attacker)
    Note over PX: bridge HYPR 2,570,012 → 12
    end

    Note over A: +2,570,000 HYPR (≈ $200K), zero capital
```

### Authorization spoof — how `onlyOtherBridge` is defeated

```mermaid
flowchart TD
    Start(["finalizeERC20Withdrawal() — external"]) --> Fin["finalizeBridgeERC20()"]
    Fin --> Mod{"onlyOtherBridge"}
    Mod --> C1{"msg.sender == messenger ?"}
    C1 -- "Honestly: only the real CrossDomainMessenger" --> Real["legit path"]
    C1 -- "Attacker: messenger was re-pointed<br/>to attacker in Step 1 ⇒ TRUE" --> C2
    C2{"messenger.xDomainMessageSender()<br/>== OTHER_BRIDGE (0x4200…0010) ?"}
    C2 -- "Attacker's contract simply<br/>returns 0x4200…0010 ⇒ TRUE" --> Pass(["✅ modifier passes"])
    Pass --> Branch{"_isOptimismMintableERC20(HYPR)?"}
    Branch -- "no (HYPR is plain ERC20)" --> Drain["⚠️ safeTransfer(attacker, amount)<br/>escrowed HYPR leaves the bridge"]
    Branch -- "yes" --> Mint["mint(attacker, amount)"]
    Drain --> Done(["2,570,000 HYPR stolen"])

    style C1 fill:#fff3e0,stroke:#ef6c00,color:#1a1a1a
    style C2 fill:#fff3e0,stroke:#ef6c00,color:#1a1a1a
    style Drain fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style Done fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
```

### Bridge state evolution

```mermaid
stateDiagram-v2
    direction TB
    [*] --> Ready
    Ready: "Initialized correctly<br/>_initialized = 2<br/>messenger = 0xf0e9a593… (real)<br/>escrow = 2,570,012 HYPR"
    Cleared: "Inside initialize(attacker)<br/>clearLegacySlot ran<br/>_initialized = 0"
    Hijacked: "After initialize(attacker)<br/>messenger = attacker<br/>_initialized = 2<br/>escrow = 2,570,012 HYPR"
    Drained: "After finalizeERC20Withdrawal<br/>messenger = attacker<br/>escrow = 12 HYPR<br/>attacker = 2,570,000 HYPR"

    Ready --> Cleared: "Step 1 — anyone calls initialize"
    Cleared --> Hijacked: "reinitializer(2) accepts 0 < 2"
    Hijacked --> Drained: "Step 2 — spoofed onlyOtherBridge<br/>safeTransfer drains escrow"
    Drained --> [*]

    note right of Cleared
        Root cause: the modifier erases
        the flag that the next modifier
        is about to check.
    end note
```

---

## Remediation

1. **Remove `clearLegacySlot` from `initialize()`.** This is the fix, shown below. If a legacy slot really
   has to be cleared, do it in a separate one-off upgrade step that only the proxy admin can run.
2. **Never write to an initializer's storage from the function it protects.** Treat `_initialized` like a
   lock. Search for raw `sstore` calls and work out which variable lives in each slot they touch.
3. **Test that the second call fails.** Initialize once, call `initialize()` again and expect a revert. This
   short test finds the bug.
4. **Remove upgrade helpers once the upgrade is done.** The comment said "this should be removed during the
   next contract upgrade". A temporary modifier in shared code reaches everyone who deploys from that code.
5. **Deploy tagged releases, and follow upstream fixes.** HYPR deployed from a development branch. The
   upstream fix had been public for ten weeks when the bridge was drained.
6. **Watch for `Initialized` events on live contracts.** On a funded bridge this event should never appear
   outside a planned upgrade. An alert or a withdrawal limit would have given the team time to react.

---

## Fix

**Stop initialize() from wiping the Initializable flag in slot 0.** `L1StandardBridge.initialize()` loses its `clearLegacySlot` modifier, whose `sstore(0, 0)` ran before `reinitializer(2)` and reset `_initialized` on every call. Nothing else changes: same storage layout, same external interface, still `reinitializer(2)`. This is the change Optimism made in commit [`f4a234c`](https://github.com/ethereum-optimism/optimism/commit/f4a234c29b90f2a86e61fc897db343bda651202c), after Hypr had deployed from the develop branch.

```diff
-    /// @notice Storage slot 0 holds a legacy value on upgraded networks. It is an empty
-    //          placeholder slot on new networks. Manually set it to 0 so that `Initializable`
-    //          can use the first storage slot. This few lines of code helps to prevent a large
-    //          diff in the source code to preserve the storage layout. This should be removed
-    //          during the next contract upgrade.
-    modifier clearLegacySlot() {
-        assembly {
-            sstore(0, 0)
-        }
-        _;
-    }
-
     /// @notice Initializer
-    ///         The fix modifier should be removed during the next contract upgrade.
-    function initialize(CrossDomainMessenger _messenger) public clearLegacySlot reinitializer(2) {
+    function initialize(CrossDomainMessenger _messenger) public reinitializer(2) {
         __StandardBridge_init({ _messenger: _messenger });
     }
```

**Why it stops the exploit.** The bridge proxy *had* been initialized: at the fork block its slot 0 holds `_initialized = 2` and slot 3 holds the real `CrossDomainMessenger` `0xf0e9…2a11`. The attack worked because `clearLegacySlot` zeroed slot 0 right before `reinitializer(2)` checked it, so the version check always passed. Without the modifier the attacker's `initialize(attacker)` reverts with "Initializable: contract is already initialized", `messenger` stays the real one, and the forged `finalizeERC20Withdrawal` is rejected by `onlyOtherBridge`. The bridge keeps all 2,570,012 HYPR (the vulnerable run leaves it 12).

**Provenance.** The OP Stack fix commit `f4a234c` ("contracts-bedrock: update reinitialize value", 4 Oct 2023) deletes `clearLegacySlot` from `L1StandardBridge` and the other L1 contracts; [rekt.news](https://rekt.news/hypr-network-rekt) names this modifier as what made the re-initialization possible and links the commit as the OP team's patch, and [Verichains](https://blog.verichains.io/p/hypers-op-stack-bridge-exploit-analysis) shows its `sstore(0, 0)` resetting the `Initializable` slot. The patch applies the commit's `L1StandardBridge` change to the verified v1.2.1 source. One deviation: the commit also raised the reinitializer version from 2 to `Constants.INITIALIZER` (3) for Optimism's own upgrade path; this patch keeps `reinitializer(2)`, because on this deployment slot 0 already holds 2 and version 3 would allow one more permissionless `initialize()`.

**Verified with Foundry.** Patched source: [patch/src/src/L1/L1StandardBridge.sol](patch/src/src/L1/L1StandardBridge.sol). Test: [test/HYPR_patch.sol](test/HYPR_patch.sol). The test etches the builder's patched runtime over the implementation `0xE468…c99C` behind the proxy.

```bash
_shared/run_poc.sh 2023-12-HYPR_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsBridge` (control, original code) | PASS: messenger becomes the attacker; bridge HYPR 2,570,012 → 12, attacker +2,570,000 HYPR |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with "Initializable: contract is already initialized"; bridge keeps 2,570,012 HYPR, messenger stays `0xf0e9…2a11`, a direct forged finalization is rejected by `onlyOtherBridge` |
| `test_patched_initializeRunsOnceOnFreshProxy` (functionality) | PASS: a fresh proxy (slot 0 cleared) is initialized once with the messenger; a second `initialize()` reverts and cannot re-point it |
| `test_patched_relayedWithdrawalStillPays` (functionality) | PASS: a withdrawal relayed from the messenger address (a stand-in relayer etched there; the real messenger's code is not in the fork state) with the L2 bridge as sender pays the user 1,000 HYPR from escrow; the same message from another L2 sender is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to `initialize()` with only `reinitializer(2)`, the call that now reverts.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not
whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2023-12-HYPR_exp -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (fork block 18,774,584). `foundry.toml` uses an
  Infura archive endpoint; the default key was swapped for a working one (`6c80b4…`) because the originally
  configured key returned HTTP 401 (invalid project id).
- Result: `[PASS] testExploit()` — the exploiter's HYPR balance goes from 0 to 2,570,000.

Expected tail:

```
Ran 1 test for test/HYPR_exp.sol:ContractTest
[PASS] testExploit() (gas: 105730)
  Exploiter HYPR balance before attack: 0.000000000000000000
  Exploiter HYPR balance after attack: 2570000.000000000000000000
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: BlockSec — https://twitter.com/BlockSecTeam/status/1735197818883588574 ; MevRefund — https://twitter.com/MevRefund/status/1734791082376941810 (HYPR, Ethereum, ~$200K). Root cause: [rekt.news](https://rekt.news/hypr-network-rekt), [Verichains](https://blog.verichains.io/p/hypers-op-stack-bridge-exploit-analysis).*
