# Decent — Anyone can update the Router address in `DcntEth`

> **Vulnerability classes:** vuln/access-control/missing-caller-check · impact/loss-of-funds/direct-drain · genome/access-roles

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_exp.sol](test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.md -->
<!-- date: 2024-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `sector/bridge` · `sector/dex` · genome: `frozen-funds` · `direct-drain` · `access-roles` · `dos-resistance`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — any address can become the DcntEth router, free-mint DcntEth, and redeem 1:1 against WETH liquidity in `DecentEthRouter` (full reserve drain) |
| **Protocol** | [Decent](https://code4rena.com/reports/2024-01-decent) — Decent ETH bridge (`DcntEth` OFT + `DecentEthRouter`) |
| **Vulnerable code** | `DcntEth.setRouter(address)` — public, no access control |
| **Bug class** | Missing access control on privileged configuration |
| **Finding** | Code4rena — Decent, 2024-01 · #30559 (H-01) · reporter **3** |
| **Report** | [2024-01-decent](https://code4rena.com/reports/2024-01-decent) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.md) |
| **Status** | Audit finding — confirmed by Decent. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `DcntEth` gates `mint`/`burn` with `onlyRouter`, but `setRouter` is **public** and unrestricted.
2. Anyone can point `router` at themselves, mint arbitrary DcntEth, and call `DecentEthRouter.redeemWeth` to pull real WETH reserves 1:1.
3. The same hijack also enables burning the router's DcntEth and DoSing liquidity functions.
4. HARM in the PoC: **100 WETH** of LP reserves drained to the attacker after a permissionless `setRouter`.

---

## The vulnerable code

Verbatim shape from `decentxyz/decent-bridge@7f90fd4` `src/DcntEth.sol`:

```solidity
function setRouter(address _router) public {
    router = _router; // @> VULN: no access control
}

function mint(address _to, uint256 _amount) public onlyRouter {
    _mint(_to, _amount);
}

function burn(address _from, uint256 _amount) public onlyRouter {
    _burn(_from, _amount);
}
```

**Fix:** restrict `setRouter` with `onlyOwner` (or a dedicated admin role).

---

## Root cause

`onlyRouter` correctly protects mint/burn, but the address that *is* the router is writable by anyone. Becoming the router is equivalent to holding the mint/burn privilege for the bridge accounting token, which is redeemable against real WETH held by the router.

---

## Preconditions

- `DcntEth` is live with `setRouter` unrestricted (audited commit).
- `DecentEthRouter` holds WETH reserves from liquidity providers (or UTB escrow).
- No privileged role required.

---

## Attack walkthrough

1. LPs deposit WETH via `addLiquidityWeth` → router holds WETH and mints DcntEth to itself.
2. Attacker calls `dcntEth.setRouter(attacker)`.
3. Attacker `mint(attacker, reserves)` and `approve` + `redeemWeth(reserves)`.
4. Router WETH balance → 0; attacker holds the full reserve amount.

---

## Diagrams

```mermaid
flowchart TD
    A["LP deposits WETH into DecentEthRouter"] --> B["Router holds WETH + DcntEth inventory"]
    B --> C["Attacker calls DcntEth.setRouter self"]
    C --> D{"onlyRouter now == attacker?"}
    D -- "yes: no access control" --> E["mint unbacked DcntEth to attacker"]
    E --> F["redeemWeth burns DcntEth for real WETH"]
    F --> G["HARM: LP reserves drained"]
```

```mermaid
sequenceDiagram
    participant LP as Liquidity provider
    participant R as DecentEthRouter
    participant D as DcntEth
    participant A as Attacker
    LP->>R: addLiquidityWeth(100)
    R->>D: mint(router, 100)
    A->>D: setRouter(attacker)
    Note over D: no onlyOwner
    A->>D: mint(attacker, 100)
    A->>R: redeemWeth(100)
    R-->>A: 100 WETH
```

## Remediation

```diff
- function setRouter(address _router) public {
+ function setRouter(address _router) public onlyOwner {
      router = _router;
  }
```

## Fix

**Restrict DcntEth.setRouter to the owner.** `setRouter` gets the `onlyOwner` modifier, so only
the deployer decides which address may mint and burn DcntEth. This is the fix Decent shipped
([decent-bridge commit 8f9e3a6](https://github.com/decentxyz/decent-bridge/commit/8f9e3a6327c2c92a24e100579e1028d064e83f1d),
"access control, set router"). The PoC's reduced `DcntEth` does not inherit `Ownable` the way
the real `OFTV2` does, so the patch adds an `owner` variable (appended after `router`, set to the
deployer) and an `onlyOwner` modifier with `Ownable`'s revert message. Nothing else changes.

```diff
     address public router;
+    address public owner = msg.sender; // FIX: the deployer, standing in for the Ownable owner OFTV2 inherits
 
     modifier onlyRouter() {
         require(msg.sender == router);
         _;
     }
 
+    modifier onlyOwner() {
+        require(msg.sender == owner, "Ownable: caller is not the owner");
+        _;
+    }
+
     /**
      * @param _router the decentEthRouter associated with this eth
      */
-    function setRouter(address _router) public {
-        router = _router; // @> VULN: no access control — anyone can become the router and mint/burn
-        // FIX: onlyOwner modifier on setRouter
+    function setRouter(address _router) public onlyOwner {
+        router = _router; // FIX: onlyOwner, as Decent shipped in decent-bridge 8f9e3a6
     }
```

**Why it stops the exploit.** The attack's first step is `setRouter(attacker)`; every later
step (the free `mint`, `redeemWeth`) depends on passing `onlyRouter`. With the fix that call
reverts with `Ownable: caller is not the owner`, because the owner is the deployer that wired up
the legitimate `DecentEthRouter`. The revert unwinds `run()`: `router` stays the
`DecentEthRouter`, no DcntEth is minted, and the router keeps all 100 WETH of LP reserves. The
owner can still set or move the router, and the router can still mint and burn.

**Provenance.** The Code4rena recommendation was to add access control to `setRouter`; Decent
did exactly that in commit 8f9e3a6 with the `onlyOwner` it inherits from `OFTV2`/`Ownable`. A
later commit ([454b00a](https://github.com/decentxyz/decent-bridge/commit/454b00a97fb024e1dc3ae048d857c1dadac666f3))
moved the check to an `AccessControl` `onlyAdmin` role; the patch follows the first, minimal fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.sol](patch/src/test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.sol);
[test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_patch.sol](test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_anyone_can_set_router_and_drain` (control, original code) | PASS: attacker becomes the router and takes all 100 WETH; router left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Ownable: caller is not the owner`; router keeps 100 WETH, attacker has 0 WETH and 0 DcntEth, `router` unchanged |
| `test_patched_ownerSetsRouterAndLiquidityWorks` (functionality) | PASS: owner sets the router, 10 WETH of liquidity mints 10 DcntEth, a 4 DcntEth redeem pays 4 WETH, the router burns, and the owner moves the router role |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed DcntEth. "Go to the fix" stops on the `onlyOwner` check that rejects
the attacker's `setRouter` call.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_exp
forge test -vvv
# Fully local -- no fork, no RPC, no anvil_state required.
```

## Sources

- AuditVault finding: [30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.md](https://github.com/Auditware/AuditVault/blob/main/findings/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.md)
- Code4rena report: [2024-01-decent](https://code4rena.com/reports/2024-01-decent)
- Vulnerable repo: [decentxyz/decent-bridge@7f90fd4](https://github.com/decentxyz/decent-bridge/blob/7f90fd4489551b69c20d11eeecb17a3f564afb18/src/DcntEth.sol) — `setRouter`, `mint`, `burn`; `DecentEthRouter.redeemWeth`
