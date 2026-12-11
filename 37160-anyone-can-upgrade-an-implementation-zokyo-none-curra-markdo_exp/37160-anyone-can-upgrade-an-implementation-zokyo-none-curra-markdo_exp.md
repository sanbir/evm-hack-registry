# Curra — anyone can upgrade a proxy and drain it

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/dependency/upgradeable-contract

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_exp.sol](test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo.md -->
<!-- date: 2024-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a non-admin replaces the implementation and takes **1000** tokens from the proxy |
| **Protocol** | Curra `ERC1967Factory.upgradeAndCall` |
| **Vulnerable code** | `upgradeTo` is called with no admin check |
| **Bug class** | Public upgrade after the admin check was removed |
| **Finding** | Zokyo — Curra · id 37160 |
| **Report** | [Zokyo Curra, 4 Jan 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-04-Curra.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo.md) |
| **Status** | The report says the issue was resolved by making the upgrade paths internal. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`ERC1967Factory` stores an admin for the proxy, but `upgrade` and `upgradeAndCall` no longer read it. Any caller can point the proxy at a contract they deployed and then `delegatecall` it. The proxy holds **1000** tokens. `drain` transfers all of them to the caller. The recorded admin is `0xbeef` and is never the caller.

A factory that requires `msg.sender == admin` reverts, and the **1000** tokens stay in the proxy. `run()` does not warp.

## The vulnerable code

```solidity
function upgradeAndCall(address proxy, address implementation, bytes memory data) public payable {
    // @> VULN: the proxy admin is not checked; anyone may replace the implementation
    VaultProxy(payable(proxy)).upgradeTo(implementation);
    if (data.length > 0) {
        (bool ok,) = proxy.call(data);
        require(ok, "call");
    }
}
```

## Root cause

The report says the admin check was removed and both upgrade functions were left public. The factory is still the only address the proxy accepts as the upgrade caller, so going through the factory is enough.

## Preconditions

- The proxy holds **1000** tokens.
- The factory's stored admin is not the attacker.
- The attacker can deploy a contract with a `drain` function.

## Attack walkthrough

1. Call `upgradeAndCall(proxy, evil, drain(attacker))`.
2. `upgradeTo` writes the new implementation. No admin comparison runs.
3. The factory calls the proxy. The proxy `delegatecall`s `drain`.
4. **1000** tokens move to the attacker. The proxy balance is **0**.

## Diagrams

```mermaid
flowchart TD
  A["Non-admin calls upgradeAndCall"] --> B["Factory skips the admin check"]
  B --> C["Proxy implementation becomes Evil"]
  C --> D["delegatecall drain"]
  D --> E["1000 tokens move to the caller"]
```

## Impact

Every token held by the proxy can be taken by the first caller who supplies an implementation. Here that amount is **1000**.

## Remediation

Require the caller to be the stored admin. Keep `upgradeAndCall` internal, as the report recommends.

## Fix

**Make the factory's upgrade functions internal.** `upgrade` and `upgradeAndCall` change from
`public payable` to `internal`, as Zokyo recommended for this finding. Only access-checked code
built on the factory can now replace a proxy's implementation. The function bodies, the storage
layout and `VaultProxy` are unchanged.

```diff
-    function upgrade(address proxy, address implementation) public payable {
+    function upgrade(address proxy, address implementation) internal {
         upgradeAndCall(proxy, implementation, "");
     }
 
-    function upgradeAndCall(address proxy, address implementation, bytes memory data) public payable {
-        // @> VULN: the proxy admin is not checked; anyone may replace the implementation
+    function upgradeAndCall(address proxy, address implementation, bytes memory data) internal {
+        // FIX: internal: only the caller's own access-checked code can replace the implementation
         VaultProxy(payable(proxy)).upgradeTo(implementation);
```

The patched copy of the PoC's `Exploit` still sends the same `upgradeAndCall(address,address,bytes)`
calldata. It goes through a one-function interface, because the patched factory no longer
declares that function externally:

```diff
-        factory.upgradeAndCall(address(proxy), address(evil), abi.encodeWithSelector(EvilLogic.drain.selector, address(this)));
+        IERC1967FactoryV1(address(factory)).upgradeAndCall(address(proxy), address(evil), abi.encodeWithSelector(EvilLogic.drain.selector, address(this)));
```

**Why it stops the exploit.** The attack relies on any caller reaching `upgradeTo` through the
factory, the one address the proxy accepts. With the fix, the factory has no external function for
that selector and no fallback, so the call reverts with empty data and `run()` reverts with it.
The proxy's implementation stays unset, the proxy keeps all **1000** tokens and the attacker gets
**0**.

**Provenance.** The fix is the recommendation in the
[Zokyo Curra report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-01-04-Curra.md):
make `upgradeAndCall` private or internal and `upgrade` internal. The report marks the finding
Resolved but does not say how, and no public Curra fix commit was found, so this is the
recommendation rather than a confirmed shipped change. `payable` is dropped because internal
functions cannot be payable. The report's related low finding says Curra's factory functions are
internal and access is checked outside the contract; the functionality test models that with an
admin-gated contract built on the patched factory. An admin check inside the factory (the
Remediation above) would also block this PoC, since the `Exploit` sets the admin to `0xbeef`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo.sol](patch/src/test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo.sol);
[test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_patch.sol](test/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_anyone_upgrades_and_drains` (control, original code) | PASS: implementation replaced, 1000 tokens drained, proxy balance 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; implementation unset, proxy keeps 1000 tokens, attacker 0 |
| `test_patched_untrustedCallerCannotUpgrade` | PASS: direct calls to the old `upgrade` and `upgradeAndCall` selectors fail; implementation unchanged, 1000 tokens stay |
| `test_patched_adminUpgradeStillWorks` | PASS: an admin-gated contract built on the patched factory upgrades the proxy to a v2 logic and runs a call through it (10 tokens paid out, 990 left); a non-admin is rejected |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops in the factory, where the call finds
no matching function and reverts.

## How to reproduce

```bash
cd evm-hack-registry/37160-anyone-can-upgrade-an-implementation-zokyo-none-curra-markdo_exp
forge test -vv
```

## Sources

- AuditVault finding 37160
- Zokyo, Curra, 4 January 2024, `src/ERC1967Factory.sol`
