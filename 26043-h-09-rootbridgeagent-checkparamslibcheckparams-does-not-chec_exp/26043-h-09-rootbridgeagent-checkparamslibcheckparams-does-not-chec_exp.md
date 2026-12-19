# Maia DAO — checkParams does not check token is underlying of hToken

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_exp.sol](test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Deposit 10 USDC, mint 10 global hEther (mismatched pair) — fund theft |
| **Protocol** | Maia DAO |
| **Finding** | Code4rena · reporter **xuwinnie** |
| **Report** | [https://code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. checkParams requires underlying exists and hToken is local, not that they pair.\n2. Attacker deposits USDC with hToken=hEther.\n3. Root mints 10 global hEther for 10 USDC.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

Deposit 10 USDC, mint 10 global hEther (mismatched pair) — fund theft

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.md)
- [Code4rena report](https://code4rena.com/reports/2023-05-maia)
- Reduced synthetic: `test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.sol` (C2 local-deploy)

## Fix

**Reject a deposit unless the underlying's local token is the hToken.** When `deposit` is greater than 0, `checkParams` and the same check inlined in `bridgeIn` return false unless `getLocalTokenFromUnder(token)` equals `hToken`. An unregistered token still fails, because its local token is the zero address. A deposit of 0 is unchanged and only checks that the hToken is local. Storage layout and the external interface are unchanged. This is the fix Maia shipped ([commit 275496d](https://github.com/Maia-DAO/eco-c4-contest/commit/275496d42d8a0e760ba6d24617b6d25bfb9dc5d2)).

```diff
     function checkParams(address _localPortAddress, DepositParams memory _dParams, uint24 _fromChain)
         internal
         view
         returns (bool)
     {
         if (
             (_dParams.amount < _dParams.deposit) //Deposit can't be greater than amount.
                 || (_dParams.amount > 0 && !IPort(_localPortAddress).isLocalToken(_dParams.hToken, _fromChain)) //Check local exists.
-                || (_dParams.deposit > 0 && !IPort(_localPortAddress).isUnderlyingToken(_dParams.token, _fromChain)) //Check underlying exists.
+                || (_dParams.deposit > 0 && IPort(_localPortAddress).getLocalTokenFromUnder(_dParams.token, _fromChain) != _dParams.hToken) //Check underlying's local token equals hToken.
         ) {
             return false;
         }
         return true;
-        // FIX: also require
-        // IPort(_localPortAddress).getLocalTokenFromUnder(_dParams.token, _fromChain) == _dParams.hToken
     }

     function bridgeIn(address recipient, CheckParamsLib.DepositParams memory dParams) external returns (bool) {
         if (
             (dParams.amount < dParams.deposit)
                 || (dParams.amount > 0 && !port.isLocalToken(dParams.hToken, FROM_CHAIN))
-                || (dParams.deposit > 0 && !port.isUnderlyingToken(dParams.token, FROM_CHAIN)) // @> VULN: checks underlying exists but NOT that getLocalTokenFromUnder[token]==hToken
+                || (dParams.deposit > 0 && port.getLocalTokenFromUnder(dParams.token, FROM_CHAIN) != dParams.hToken) // FIX: registered local token of the underlying must equal hToken
         ) {
-            // FIX: || (port.getLocalTokenFromUnder(dParams.token, FROM_CHAIN) != dParams.hToken)
             return false;
         }
         port.bridgeToRoot(recipient, dParams.hToken, dParams.deposit, FROM_CHAIN);
```

**Why it stops the exploit.** The attack deposits 10 USDC with `hToken` set to hEther. `getLocalTokenFromUnder(USDC)` is hUSDC, so `bridgeIn` returns false and `RootPort` mints nothing. `run()` then requires a balance of 10 global hEther, reverts with `minted 10 hEther for 10 USDC`, and the USDC transfer rolls back. The attacker keeps 10 USDC and holds 0 global hEther.

**Provenance.** Maia confirmed H-09 and pointed at [branch 687](https://github.com/Maia-DAO/eco-c4-contest/tree/687). The `checkParams` change on that branch is commit 275496d, which replaces `isUnderlyingToken(token)` with `getLocalTokenFromUnder(token) != hToken`. The commit wraps that clause over four lines; this patch keeps it on one line. `CheckParamsLib.checkParams` is not called on this path (`bridgeIn` inlines it), so both copies are updated. The finding's sample attack uses amount 0 and deposit 10, which the existing `amount < deposit` check already rejects; this PoC uses amount = deposit = 10, which is the path that mints.

**Verified with Foundry.** The patched copy is [patch/src/test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.sol](patch/src/test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec.sol). [test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_patch.sol](test/26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_patch.sol) runs the same `Exploit` against it.

```bash
cd 26043-h-09-rootbridgeagent-checkparamslibcheckparams-does-not-chec_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_deposit_usdc_mint_hether` (control, original code) | PASS: 10 global hEther minted (`10000000000000000000`), 10 USDC spent |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `minted 10 hEther for 10 USDC`; global hEther balance 0, attacker still holds `10000000000000000000` USDC |
| `test_patched_matchedDepositMintsPairedGlobalToken` (honest deposits) | PASS: 10 USDC mints 10 ghUSDC and 4 WETH mints 4 ghETH; USDC named as hEther returns false and mints nothing; a matched `bridgeIn` of 1 USDC mints 1 more ghUSDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the check that USDC's local token is not hEther.
