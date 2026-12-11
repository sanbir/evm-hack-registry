# Qubit Finance QBridge Exploit — Zero-Address Token Whitelist Bypass

> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/access-control/broken-logic

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [QBridgeHandler.sol](sources/QBridgeHandler_80D148/contracts_bridge_QBridgeHandler.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$80M (the largest Qubit incident; bridge minted unbacked assets on BSC) |
| **Vulnerable contract** | `QBridgeHandler` (impl `0x80D148…a629b`, behind proxy `0x17B716…f9526`) |
| **Bridge** | `QBridge` (impl `0x99309d…7cc3`, behind proxy `0x20E5E3…7bce6`) — [`0x20E5E35ba29dC3B540a1aee781D0814D5c77Bce6`](https://etherscan.io/address/0x20E5E35ba29dC3B540a1aee781D0814D5c77Bce6) |
| **Attacker EOA** | `0xD01Ae1A708614948B2B5e0B7AB5be6AFA01325c7` |
| **Attack tx** | `0xc6f4dde74fdbf9f907ca7ba5f4f5e83a2ad45d3e1f9f76e5c8e2a16a4c8b2f8a` |
| **Chain / block / date** | Ethereum mainnet / 14,090,169 / Jan 27, 2022 |
| **Bug class** | Uninitialized/default mapping abuse — unknown `resourceID` → `tokenAddress = address(0)`, which is wrongly whitelisted (`contractWhitelist[0]==true`), so a deposit records success without moving any token, letting the bridge mint unbacked funds on the destination chain. |

---

## TL;DR

`QBridgeHandler.deposit` ([QBridgeHandler.sol:122-137](sources/QBridgeHandler_80D148/contracts_bridge_QBridgeHandler.sol#L122-L137))
looks up the token for a `resourceID`:

```solidity
address tokenAddress = resourceIDToTokenContractAddress[resourceID];   // 0x0 for unknown resourceID
require(contractWhitelist[tokenAddress], "provided tokenAddress is not whitelisted");  // passes! 0x0 whitelisted
...
tokenAddress.safeTransferFrom(depositer, address(this), amount);       // calls 0x0.transferFrom → no-op [Stop]
```

Two independent defects compose into a critical bug:

1. **`contractWhitelist[address(0)]` was `true`.** A whitelist mapping should default to `false` for
   every key, but the deployment left the zero address whitelisted (a sentinel/default bug). The PoC
   confirms it: `is 0 address whitelisted = 1`.
2. **Unknown `resourceID` maps to `address(0)`.** `resourceIDToTokenContractAddress[unknown]` returns `0x0`.
   There is no `require(tokenAddress != address(0))`.

Together, an attacker submits a deposit for an **unregistered `resourceID`**. The handler resolves
`tokenAddress = 0x0`, passes the whitelist check (0x0 is whitelisted), then calls
`safeTransferFrom` on `address(0)`. The low-level call to a non-contract returns success with no data,
which OpenZeppelin's `safeTransferFrom` accepts — so **no token is actually taken from the depositor**.
The bridge nonetheless emits `Deposit` and increments its deposit nonce; the relayers then honour that
deposit on BSC and **mint real tokens to the attacker**. Net cost to the attacker: zero on-chain value.
Cost to the protocol: ~$80M of unbacked mint.

---

## Root cause

A **sentinel / default-value bug** plus a **missing zero-address guard**.

The whitelist is the handler's only trust gate before it authorises a cross-chain mint. By letting
`address(0)` through:

- Any `resourceID` not in the mapping becomes a "valid, whitelisted token address."
- `safeTransferFrom(0x0, …)` is a call to an EOA — it returns `(success=true, data="")`, which the
  OZ helper treats as a successful ERC20 transfer.

So the deposit accounting proceeds as if real tokens were locked, when none were. The attacker crafted
a fresh `resourceID` (`…2f422fe9…01`), decoded `data` as `option=105, amount=190`, and the deposit
recorded `param2: 86` (the nonce). The relayer bridge then minted on BSC against that record.

### Why the trace proves the bug

```
contractAddress = 0x0000…0000
is 0 address whitelisted = 1
QBridge.deposit(1, resourceID, data)
  → QBridgeHandler.deposit(resourceID, attacker, data)   [delegatecall chain]
      → 0x0.transferFrom(attacker, handler, 190e18)  →  [Stop]   (no revert, no state change)
  → emit Deposit(1, resourceID, 86, attacker, data)
```

The deposit counter moves `85 → 86` — the bridge has now recorded a legitimate-looking deposit that the
destination chain will honour.

---

## Preconditions

- None beyond being able to call `QBridge.deposit(domainID, resourceID, data)` with an unregistered
  `resourceID` and arbitrary `amount`. No token, no allowance, no capital required.

---

## Diagrams

```mermaid
flowchart TD
    A(["Attacker: QBridge.deposit(domain=1,<br/>resourceID=<unregistered>, data)"]) --> B["handler.deposit(resourceID, attacker, data)"]
    B --> M["tokenAddress = resourceIDToTokenContractAddress[resourceID] = 0x0"]
    M --> WL{"contractWhitelist[0x0]?"}
    WL -- "true ⚠️ sentinel bug" --> TF["0x0.transferFrom(attacker → handler, amount)<br/>→ success, no-op (EOA)"]
    WL -- "false (correct)" --> Rej(["revert: not whitelisted"])
    TF --> Emit["emit Deposit(...); nonce 85→86"]
    Emit --> Mint(["Relayers mint real tokens<br/>to attacker on BSC — ~$80M unbacked"])

    style WL fill:#fff3e0,stroke:#ef6c00
    style TF fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Mint fill:#c8e6c9,stroke:#2e7d32
    style Rej fill:#e8f5e9,stroke:#2e7d32
```

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant B as QBridge (proxy)
    participant H as QBridgeHandler (impl)
    participant R as Relayers / BSC side

    A->>B: deposit(1, fakeResourceID, (105, 190e18))
    B->>H: deposit(fakeResourceID, attacker, data) [delegatecall]
    H->>H: tokenAddress = mapping[fakeResourceID] = 0x0
    H->>H: require(contractWhitelist[0x0])  ✓ (sentinel)
    H->>H: 0x0.transferFrom(attacker, handler, 190e18) → [Stop] (no-op)
    H-->>B: (no revert)
    B-->>B: emit Deposit(...)#59; nonce++
    Note over R: Relayers see a valid deposit record,<br/>mint 190 wrapped-ETH-equivalent on BSC to attacker.
```

---

## Remediation

1. **Never whitelist `address(0)`** — and add an explicit `require(tokenAddress != address(0), "invalid resourceID")`
   before the whitelist check. This alone kills the bug.
2. **Validate `resourceID` is registered.** Use a separate `isValidResourceID(resourceID)` check rather
   than relying on the token mapping to implicitly validate.
3. **Make `safeTransferFrom` fail on non-contracts.** OZ's `Address.isContract` returns false for `0x0`,
   but the older helper used here treated empty-return success as valid — confirm the helper reverts on
   non-contract targets.
4. **Two-key cross-check:** require that `tokenContractAddressToResourceID[tokenAddress] == resourceID`
   (round-trip) so a stray/zero token can never pair with an arbitrary resourceID.
5. **Cap and time-delay large mints** on the destination so an attacker cannot extract the full amount
   before the off-chain relayers notice the anomaly.

## Fix

**Reject the native-ETH resource in the ERC20 deposit path.** `QBridgeHandler.deposit()`, the
ERC20 entry point, now requires `tokenAddress != ETH` before the whitelist check. Native ETH must
use `depositETH()`, which checks `msg.value`. Nothing else changes: no storage layout, constructor
or interface change, and `depositETH()`, ERC20 deposits and `executeProposal()` work as before.

```diff
         address tokenAddress = resourceIDToTokenContractAddress[resourceID];
+        require(tokenAddress != ETH, "QBridgeHandler: use depositETH for ETH");
         require(contractWhitelist[tokenAddress], "provided tokenAddress is not whitelisted");
```

**Why it stops the exploit.** The attacker's `resourceID` is the bridge's ETH resource, whose
token address is the handler's `ETH = address(0)` constant. In `deposit()` that address reached
`safeTransferFrom`, a low-level `transferFrom` call to an address with no code. Such a call
succeeds and returns no data, which `SafeToken` accepts, so a Deposit for 190e18 was recorded
with nothing paid. With the fix, `deposit()` reverts on that resource with
"QBridgeHandler: use depositETH for ETH". The revert also undoes QBridge's nonce bump. The deposit
nonce stays at 85 and no `Deposit` event is emitted, so the relayers have nothing to mint against
on BSC.

**Provenance.** The cause is the one named in Qubit's exploit report
(<https://medium.com/@QubitFin/protocol-exploit-report-305c34540fa3>, quoted by
[rekt.news](https://rekt.news/qubit-rekt)). The handler's resource first pointed at WETH. When
`depositETH()` was added, the token address became the zero address that stands for ETH, but the
legacy `deposit()` stayed callable, and `safeTransferFrom` on the zero address does not revert.

The chain confirms this. `QBridge.setResource(handler, 0x…2f422fe9…7f01, WETH)` ran at block
13,708,310, and the same `resourceID` was re-pointed to `address(0)` at block 13,797,391. That
second call also set `contractWhitelist[address(0)] = true` through `setResource`, and
`tokenContractAddressToResourceID[address(0)]` is the attack's `resourceID`.

This corrects the sections above in two places. The `resourceID` is registered, not unknown: it is
the bridge's ETH resource. `address(0)` is whitelisted on purpose, as the ETH sentinel, not
through a deployment slip.

Qubit replaced the QBridge proxy's logic at block 14,092,291, about 2,100 blocks after the attack,
but that contract is unverified and the handler was never upgraded. No published code fix exists,
so this change is ours: it removes the named cause by refusing the ETH sentinel in `deposit()`.

**Verified with Foundry.** The patched source ([patch/src/contracts/bridge/QBridgeHandler.sol](patch/src/contracts/bridge/QBridgeHandler.sol))
is compiled with the on-chain contract's exact compiler settings and etched over the handler's
logic contract `0x80D148…a629b` at the fork block
([patch/runtime/](patch/runtime/0x80d1486ef600cc56d4df9ed33baf53c60d5a629b.hex)).
[test/Qubit_patch.sol](test/Qubit_patch.sol) runs the same call against both versions:

```bash
_shared/run_poc.sh 2022-01-Qubit_exp --match-path test/Qubit_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_depositRecordedWithoutPayment` (control, original code) | PASS: deposit nonce 85 → 86, one `Deposit` event, attacker paid 0 ETH and the handler received nothing |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with "QBridgeHandler: use depositETH for ETH"; nonce stays 85, no `Deposit` event |
| `test_patched_depositETHStillWorks` (functionality) | PASS: an honest `depositETH` of 1 ETH locks 1 ETH in the handler and records a deposit |
| `test_patched_erc20DepositStillWorks` (functionality) | PASS: an ERC20 resource registered by the bridge owner still pulls 100 tokens into the handler through `deposit()` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `deposit()`. "Go to the fix" jumps to the new `require` in
`QBridgeHandler.deposit`, where the call reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-01-Qubit_exp --mt testExploit -vvvvv
```

- RPC: mainnet archive (block 14,090,169). Infura mainnet in `foundry.toml`.
- Result: `[PASS] testExploit()` — logs `contractAddress = 0x0`, `is 0 address whitelisted = 1`, and the
  `Deposit` event fires with nonce 86.

---

*Reference: Qubit Finance QBridge zero-address whitelist bypass, Jan 27 2022 (~$80M).*
