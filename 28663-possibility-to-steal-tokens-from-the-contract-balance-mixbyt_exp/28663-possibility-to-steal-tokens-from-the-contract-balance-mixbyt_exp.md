# Cover Protocol — unlimited approve lets an attacker take 1000 DAI off the router

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-validation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt_exp.sol](test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.md -->
<!-- date: 2021-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the attacker receives **N = 1,000 DAI** from the router |
| **Protocol** | Cover Protocol `CoverRouter` |
| **Vulnerable code** | `approve(_spender, uint256(-1))` with no protocol check |
| **Bug class** | Unlimited allowance plus a failed `addCover` that still succeeds |
| **Finding** | MixBytes — Cover Protocol Peripheral, 11 January 2021 · id 28663 |
| **Report** | [Cover Protocol Peripheral](https://github.com/mixbytes/audits_public/blob/master/Cover%20Protocol/Cover%20Protocol%20Peripheral/README.md#2-possibility-to-steal-tokens-from-the-contract-balance) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.md) |
| **Status** | Reproduced. `uint256(-1)` is written as `type(uint256).max` so solc 0.8 accepts it. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`addCoverAndCreatePools` pulls the depositor's collateral onto the router and approves `_protocol` for the maximum uint256. `_protocol` is not checked. The attacker's `addCover` returns false, so the **1,000 DAI** stays on the router, and the attacker `transferFrom`s it.

The depositor ends at 0. The router ends at 0. The attacker holds **1,000 DAI**.

## The vulnerable code

```solidity
if (_token.allowance(address(this), _spender) < _amount) {
    // @> VULN: audited approve(_spender, uint256(-1))
    _token.approve(_spender, type(uint256).max);
}
```

The audited source is Solidity 0.7 and writes `uint256(-1)`. That literal does not compile on 0.8. The value is the same maximum.

## Root cause

Two missing checks stack. The spender of the unlimited allowance is whatever address the caller passed as `_protocol`. And a false return from `addCover` does not revert or refund, so the tokens the router just pulled are left sitting under that allowance.

## Preconditions

- A depositor holds 1,000 DAI and calls the router with the attacker's address as the protocol.
- `addCover` on that address returns false and does not move the tokens itself.

## Attack walkthrough

1. Mint 1,000 DAI to the depositor.
2. The depositor approves the router and calls `addCoverAndCreatePools(attacker, DAI, 1000)`.
3. The router pulls 1,000 DAI.
4. The allowance is below the amount, so the router approves `type(uint256).max` to the attacker.
5. `addCover` returns false. The DAI is still on the router.
6. The attacker `transferFrom`s 1,000 DAI to themselves.

Control: the router accepts only one protocol address and reverts before the pull when the caller names anyone else. The depositor still holds 1,000 DAI.

## Diagrams

```mermaid
flowchart TD
  A["Depositor sends 1000 DAI into the router"] --> B["Router approves the attacker for the maximum"]
  B --> C["addCover returns false"]
  C --> D["1000 DAI stays on the router"]
  D --> E["Attacker transferFrom pulls N"]
  E --> F["Depositor and router are at 0"]
```

## Impact

The depositor loses **1,000 DAI**. The attacker holds it. Any later balance left on the router is exposed to the same allowance.

## Remediation

Approve only the amount this call needs, and only to a known protocol. If `addCover` returns false, revert and send the collateral back.

## Fix

**Approve only this deposit and revert if addCover fails.** `_forceApprove` sets the allowance to `_amount` instead of `type(uint256).max`. `_addCover` requires `addCover` to return true, then sends any collateral still on the router back to the caller. Storage layout and the external interface stay the same. `CoverRouterFixed` in the same file is unchanged.

```diff
     function _addCover(address _protocol, uint256 _amount) internal {
         _forceApprove(token, _protocol, _amount);
-        IProtocol(_protocol).addCover(_amount);
+        require(IProtocol(_protocol).addCover(_amount), "addCover");
+        uint256 left = token.balanceOf(address(this));
+        if (left != 0) token.transfer(msg.sender, left);
     }
 
-    /// Audited helper. No check that _spender is a real protocol.
+    /// Approve only this call's amount. A failed addCover must not leave collateral here.
     function _forceApprove(Collateral _token, address _spender, uint256 _amount) internal {
         if (_token.allowance(address(this), _spender) < _amount) {
-            // @> VULN: audited `approve(_spender, uint256(-1))` grants the caller-chosen protocol the whole balance
-            _token.approve(_spender, type(uint256).max);
+            _token.approve(_spender, _amount);
         }
     }
```

**Why it stops the exploit.** The attacker's `addCover` returns false. `require(..., "addCover")` reverts that call, so the 1000 DAI pull and the allowance are rolled back and `transferFrom` never runs. With the 1000 DAI minted before the call, the depositor still holds 1000, the router stays at 0, and the attacker holds 0. An honest `addCover` that pulls the full amount still receives 1000 DAI and leaves the router empty. One that pulls half receives 500 and the other 500 is returned to the depositor.

**Provenance.** This follows MixBytes' recommendation for finding 2: do not use an unlimited approve, and check that the router does not keep the collateral ([Cover Protocol Peripheral](https://github.com/mixbytes/audits_public/blob/master/Cover%20Protocol/Cover%20Protocol%20Peripheral/README.md#2-possibility-to-steal-tokens-from-the-contract-balance)). The report marks the finding fixed at `cover-peripheral` commit `492741bc` (final commit `cbf6f30`). That repository is no longer public, so the patch follows the written recommendation rather than that diff. It does not add a protocol allowlist. The exploit deploys the router, so a constructor-set allowlist would be the attacker's own address. The Remediation section above also says "only to a known protocol"; that check is not part of this patch.

**Verified with Foundry.** Patched contracts: [patch/src/test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.sol](patch/src/test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.sol). Tests: [test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt_patch.sol](test/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_unlimited_approve_drains_the_router` (control, original code) | PASS: attacker holds 1000 DAI, router 0, depositor 0, allowance `type(uint256).max` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `addCover`; depositor keeps 1000 DAI, router 0, attacker 0 |
| `test_patched_honestCoverLeavesRouterEmpty` (functionality) | PASS: a full pull leaves the protocol with 1000 DAI and the router empty; a half pull returns the other 500 to the depositor |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `require` that reverts when `addCover` returns false.

## Sources

- [AuditVault finding 28663](https://github.com/Auditware/AuditVault/blob/main/findings/28663-possibility-to-steal-tokens-from-the-contract-balance-mixbyt.md)
- [MixBytes Cover Protocol Peripheral, 11 January 2021](https://github.com/mixbytes/audits_public/blob/master/Cover%20Protocol/Cover%20Protocol%20Peripheral/README.md#2-possibility-to-steal-tokens-from-the-contract-balance)
- [CoverRouter.sol at d5b37e34](https://github.com/CoverProtocol/cover-peripheral/blob/d5b37e34d47abec3252cdabd46e55e34a72421d4/contracts/CoverRouter.sol)

### Taxonomy

- `vuln/access-control/missing-check` · `vuln/logic/missing-validation`
