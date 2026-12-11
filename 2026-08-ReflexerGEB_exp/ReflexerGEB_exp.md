# Reflexer GEB — unauthenticated `GebProxyActions.quitSystem` drains library-owned SAFEs

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/access-control/missing-owner-check · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Source test: [test/ReflexerGEB_exp.sol](test/ReflexerGEB_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **5.943599831844387377 ETH** (~$14K) leftover ETH-A collateral [output.txt](output.txt) |
| **Vulnerable contract** | Shared library `GebProxyActions` — [`0x84FE452d9fb495A335C74a225e6AD52C35eB8616`](https://etherscan.io/address/0x84fe452d9fb495a335c74a225e6ad52c35eb8616) |
| **SAFE manager** | `GebSafeManager` — [`0xdF88b73462abD08f145b4b31edf4966C7129B255`](https://etherscan.io/address/0xdF88b73462abD08f145b4b31edf4966C7129B255) |
| **Attacker EOA** | [`0xB929C7215c0ec8EbAD5fBf73b1Da63bccfFf1896`](https://etherscan.io/address/0xB929C7215c0ec8EbAD5fBf73b1Da63bccfFf1896) |
| **Attack contract** | [`0x6a213f0b5bd9eed865d3e2efc867b73dfe9039e7`](https://etherscan.io/address/0x6a213f0b5bd9eed865d3e2efc867b73dfe9039e7) |
| **Attack tx** | [`0xfbce28e35c26358110dd9ed91f9ceef588acb264c3cf6c573df65ca21335058f`](https://etherscan.io/tx/0xfbce28e35c26358110dd9ed91f9ceef588acb264c3cf6c573df65ca21335058f) |
| **Chain / block / date** | Ethereum / fork **25,883,378** (attack−1) / 2026-09-01 |
| **Bug class** | Stateless proxy-actions library is the registered `ownsSAFE` owner; its public `quitSystem` is callable directly, so `msg.sender == library` passes `safeAllowed` |

---

## TL;DR

GebProxyActions is a **shared, stateless** "proxy actions" library. It is meant to be **DELEGATECALLed** through each user's DSProxy so that, from `GebSafeManager`'s point of view, `msg.sender` is the per-user proxy that owns the SAFE.

Several ETH-A SAFEs (ids **3, 5, 8, 18**) were instead registered with `ownsSAFE[safe] ==` the library's **own** address `0x84FE…`. `GebProxyActions.quitSystem(manager, safe, dst)` is a plain **public** function with **no authentication**. Called **directly** on the library (not via a proxy), the manager sees `msg.sender == library == ownsSAFE[safe]`, so `safeAllowed` passes. Anyone can migrate those SAFEs' collateral to an address they choose.

The system has been in **Global Settlement since January 2021**. Per SAFE the flow is:

1. `GlobalSettlement.processSAFE` — clears debt, leaving free collateral in the handler.
2. `GebProxyActions.quitSystem` — moves that collateral into the attacker's SAFEEngine balance (**the bug**).
3. `GlobalSettlement.freeCollateral` — converts it to internal ETH-A `tokenCollateral`.

Then one `CollateralJoin.exit` + `WETH.withdraw` turns the pile into ETH. **5.9436 ETH**.

Dormant leftover of a shut-down protocol — still a permissionless theft of other users' funds.

---

## Background

Reflexer GEB is a RAI-style CDP: `SAFEEngine` holds locked collateral / generated debt; `GebSafeManager` maps SAFE ids to handlers and owners; users normally act through a DSProxy that DELEGATECALLs into GebProxyActions so the manager attributes `msg.sender` to the proxy.

`quitSystem(safe, dst)` on the manager migrates a SAFE's collateral to `dst`, gated by `ownsSAFE[safe] == msg.sender` (or an allowance). That gate is correct **if** the owner is a per-user proxy. It is catastrophic if the owner is a **shared library** whose helpers are public.

---

## The vulnerable code

GebProxyActions (verified; conceptual):

```solidity
function quitSystem(address manager, uint safe, address dst) public {
    // NO auth. Forwards as msg.sender == this library.
    GebSafeManagerLike(manager).quitSystem(safe, dst);
}
```

GebSafeManager:

```solidity
function quitSystem(uint safe, address dst) public {
    require(ownsSAFE[safe] == msg.sender || safeCan[ownsSAFE[safe]][msg.sender] == 1, "not allowed");
    // migrate collateral from safes[safe] handler to dst
}
```

When `ownsSAFE[3] == address(GebProxyActions)` and a stranger calls `GebProxyActions.quitSystem(manager, 3, attacker)`, `msg.sender` on the manager **is** the library. The require passes.

---

## Root cause


## Secondary analysis (@exvulsec)

> Missing auth on GebProxyActions.quitSystem: library-owned SAFEs make the shared proxy-actions contract a public withdraw button (msg.sender == ownsSAFE[safe])

Source: https://x.com/exvulsec/status/2094819509031117198


Two mistakes:

1. **Mis-registered owners.** Those four SAFEs should have been owned by user DSProxies. They were owned by the singleton actions library (likely a constructor/open-SAFE path that used `address(this)` of the library instead of the proxy).
2. **Unauthenticated library API.** Proxy-action helpers that mutate positions must either be `internal` (only DELEGATECALL) or check `msg.sender` is a known proxy. A public `quitSystem` on a contract that *is* an owner is a public withdraw button.

Global Settlement does not cause the bug; it only makes `processSAFE` + `freeCollateral` the cash-out path for leftover ETH-A.

---

## Preconditions

- `ownsSAFE[id] == GebProxyActions` for ids 3, 5, 8, 18 (true at the fork).
- System in Global Settlement so `processSAFE` / `freeCollateral` succeed.
- Attacker contract allows the manager as a SAFEEngine modifier (`approveSAFEModification` + `allowHandler`).

---

## Attack walkthrough

From [test/ReflexerGEB_exp.sol](test/ReflexerGEB_exp.sol):

```
SAFE ids = [3, 5, 8, 18]
for each:
  require ownsSAFE[id] == PROXY_ACTIONS
  processSAFE(ETH-A, handler)
  PROXY_ACTIONS.quitSystem(manager, id, this)   // THE BUG
  freeCollateral(ETH-A)
CollateralJoin.exit(this, tokenCollateral)
WETH.withdraw
```

```
Attacker ETH profit: 5.943599831844387377
[PASS] testExploit()
```

Matches the live tx to the wei (within 1e15).

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker contract
    participant L as GebProxyActions library
    participant M as GebSafeManager
    participant G as GlobalSettlement
    participant J as ETH-A CollateralJoin

    Note over M: ownsSAFE 3,5,8,18 == library

    loop SAFE ids 3 5 8 18
        A->>G: processSAFE ETH-A handler
        A->>L: quitSystem(manager, safe, attacker)
        L->>M: quitSystem(safe, attacker)
        Note over M: msg.sender is the library<br/>ownsSAFE check passes
        A->>G: freeCollateral ETH-A
    end
    A->>J: exit tokenCollateral
    Note over A: 5.9436 ETH
```

```mermaid
flowchart TD
    Intended["Intended: DSProxy DELEGATECALLs library<br/>manager sees msg.sender = user proxy"]
    Actual["Actual: ownsSAFE = library address"]
    Call["Anyone CALLs library.quitSystem"]
    Pass["Manager: msg.sender == library == owner"]
    Drain["Collateral migrates to attacker"]
    Intended -.->|"broke at SAFE open"| Actual
    Actual --> Call --> Pass --> Drain
    style Call fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Never register a shared library as `ownsSAFE`.** Opening a SAFE from a DELEGATECALL context must store the proxy (`address(this)` in the proxy's storage), not the library.
2. **Do not expose mutating helpers as `public` on the library.** Make them `internal`, or require the caller is a factory-created DSProxy.
3. **Migrate leftover library-owned SAFEs** to a timelocked recovery contract (too late here).
4. After Global Settlement, sweep remaining collateral through a governed process rather than leaving `quitSystem` live.

---

## Fix

**Make the SAFE-management helpers of GebProxyActions delegatecall-only.** The 13 public helpers
that forward an owner-gated `GebSafeManager` / `SAFEEngine` call with the authority of
`address(this)` (`quitSystem`, `transferCollateral`, `transferInternalCoins`,
`modifySAFECollateralization`, `transferSAFEOwnership`, `allowSAFE`, `allowHandler`, `enterSystem`,
`moveSAFE`, `protectSAFE`, `openSAFE`, `approveSAFEModification`, `denySAFEModification`) get an
`onlyDelegateCall` modifier: `require(address(this) != GebProxyActions)`. Composite actions
(`freeETH`, `repayAllDebtAndFreeETH`, `openLockETHAndGenerateDebt`, …) call these helpers
internally, so they inherit the guard. Each change is one modifier on an existing line; the
library has no storage and no function signature changes.

```diff
     function quitSystem(
         address manager,
         uint safe,
         address dst
-    ) public {
+    ) public onlyDelegateCall {
         ManagerLike(manager).quitSystem(safe, dst);
     }
```

The same one-word change is made on the other 12 helpers. The modifier is appended at the end of
the contract, so no existing line moves:

```diff
         CollateralJoinLike(collateralJoin).exit(msg.sender, collateralAmount);
+    }
+
+    // The helpers above act with the authority of address(this). Called directly on the shared
+    // library, address(this) is the library itself, which owns SAFEs opened by direct calls.
+    // A redeploy would store `self = address(this)` in an immutable; this is the deployed address.
+    address constant GEB_PROXY_ACTIONS = 0x84FE452d9fb495A335C74a225e6AD52C35eB8616;
+
+    modifier onlyDelegateCall() {
+        require(address(this) != GEB_PROXY_ACTIONS, "GebProxyActions/delegatecall-only");
+        _;
     }
 }
```

**Why it stops the exploit.** The attack only works because the exploit CALLs
`GebProxyActions.quitSystem` on the library itself, so `GebSafeManager` sees
`msg.sender == library == ownsSAFE[safe]`. With the guard, a direct call has
`address(this) == GebProxyActions` and reverts with `GebProxyActions/delegatecall-only` before the
manager is reached. The whole `run()` unwinds (including `processSAFE`): SAFEs 3, 5, 8 and 18 keep
their 6.7 ETH-A of locked collateral and their debt, and the exploit gains 0 ETH instead of
5.9436 ETH. The same guard closes the other ways to use the library's ownership, such as a direct
`transferSAFEOwnership` or `transferCollateral`. Through a user's DSProxy, `address(this)` is the
proxy, so normal use is unchanged.

**Provenance.** Derived. No Reflexer post-mortem, fix commit or patched redeploy was found: the
system has been in Global Settlement since 2021, the
[exvulsec alert](https://x.com/exvulsec/status/2094819509031117198) only names the cause, and the
current `reflexer-labs/geb-proxy-actions` source still has an unguarded `quitSystem` (only a
"unsafe if you call them directly" comment). The guard implements Remediation item 2 above
(callable only through a proxy). It also covers `openSAFE`: the composite `open*` actions call
`openSAFE(manager, collateralType, address(this))`, so a direct call to one of them registers the
library as the owner. That is the likely origin of the library-owned SAFEs (item 1). A fresh
deployment would store `self = address(this)` in an immutable. The patched runtime is placed over
the deployed one and cannot run a constructor, so the guard compares against the library's own
address as a constant.

**Verified with Foundry.** The patched source ([patch/src/GebProxyActions.sol](patch/src/GebProxyActions.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.6.7) and etched over the
live library at the fork block
([patch/runtime/](patch/runtime/0x84fe452d9fb495a335c74a225e6ad52c35eb8616.hex)).
[test/ReflexerGEB_patch.sol](test/ReflexerGEB_patch.sol) runs the same `Exploiter` against both
versions:

```bash
_shared/run_poc.sh 2026-08-ReflexerGEB_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsLibraryOwnedSafes` (control, original code) | PASS: SAFEs 3/5/8/18 go from 6.7 to 0 ETH-A locked; attacker profit 5.943599831844387377 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `GebProxyActions/delegatecall-only`; 6.7 ETH-A stays locked, debt unchanged, attacker gains 0 ETH |
| `test_patched_directHelperCallsRevert` | PASS: direct `transferSAFEOwnership` / `transferCollateral` on the library revert too; SAFE 5 stays library-owned |
| `test_patched_proxyOwnerCanStillQuitSystem` (functionality) | PASS: a SAFE owned by a DSProxy-style proxy quits through the patched library by DELEGATECALL; 1.858614724701410896 ETH-A moves to the owner's proxy |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed library. "Go to the fix" jumps to the `onlyDelegateCall` check that
rejects the direct `quitSystem` call.

---

## How to reproduce

```bash
_shared/run_poc.sh 2026-08-ReflexerGEB_exp --mt testExploit -vvvvv
```

Expected: `[PASS] testExploit()` with `Attacker ETH profit: 5.943599831844387377`.

---

*Reference: https://x.com/exvulsec/status/2094819509031117198*
