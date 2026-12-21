# P2P Yield Proxy: the deposit fee residual stays in the proxy with no withdraw path

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/state-update

> **Reproduction:** cheatcode-free local synthetic. `_deposit` uses the audited formula. Full trace: [output.txt](output.txt). PoC: [test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por_exp.sol](test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/staking` · `severity/high` · MixBytes P2P.org Staking Lending Proxy, May 2025

## Key info

| | |
|---|---|
| **Protocol** | P2P.org Staking Lending Proxy |
| **Finding** | MixBytes, AuditVault 56810, high |
| **Vulnerable code** | `P2pYieldProxy._deposit` |
| **Harm** | 2000 of 10000 YLD stays in the proxy after the user withdraws everything the books will pay |
| **Chain** | local synthetic |

## TL;DR

`_deposit` pulls `amount` and forwards `amount * s_clientBasisPointsOfDeposit / 10_000`. With the client share at 8000 bps, a 10000 YLD deposit forwards 8000 and leaves 2000 sitting on the proxy. `deposits[user]` is 8000. `withdrawAll` returns 8000. The 2000 is not tracked and has no transfer. The fixed deposit sends that residual to the treasury, and the proxy balance after withdraw is 0.

## The vulnerable code

```solidity
uint256 amountToDepositAfterFee = amount * s_clientBasisPointsOfDeposit / 10_000;
token.approve(address(underlying), amountToDepositAfterFee);
// @> VULN: amount - amountToDepositAfterFee stays in this proxy with no withdrawal path
underlying.deposit(amountToDepositAfterFee);
deposits[msg.sender] += amountToDepositAfterFee;
```

## Diagrams

```mermaid
flowchart TD
    A["User deposits 10000 YLD"] --> B["Client bps is 8000"]
    B --> C["8000 is forwarded to the underlying"]
    C --> D["2000 stays on the proxy"]
    D --> E["deposits records 8000 only"]
    E --> F["withdrawAll pays 8000"]
    F --> G["Proxy still holds 2000 YLD"]
```

## Fix

**Forward the deposit residual to the treasury.** `_deposit` still pulls `amount` and still forwards `amount * s_clientBasisPointsOfDeposit / 10_000` to the underlying. After that split it now transfers `amount - amountToDepositAfterFee` to the treasury, so the fee is no longer left on the proxy. The constructor, `withdrawAll`, and the deposit accounting are unchanged. This is the fix P2P.org shipped ([commit b7b2a4f](https://github.com/p2p-org/p2p-lending-proxy/commit/b7b2a4ff5b321afa7d9edaddf62953411eab8ff0)).

```diff
     mapping(address => uint256) public deposits;
+    // The reduction has no treasury field; keep the constructor Exploit already calls
+    // and use the same 0xBEEF treasury as P2pYieldProxyFixed.
+    address public constant treasury = address(0xBEEF);

     function _deposit(uint256 amount) external {
         token.transferFrom(msg.sender, address(this), amount);
         uint256 amountToDepositAfterFee = amount * s_clientBasisPointsOfDeposit / 10_000;
+        uint256 residual = amount - amountToDepositAfterFee;
+        if (residual > 0) token.transfer(treasury, residual);
         token.approve(address(underlying), amountToDepositAfterFee);
-        // @> VULN: amount - amountToDepositAfterFee stays in this proxy with no withdrawal path
         underlying.deposit(amountToDepositAfterFee);
         deposits[msg.sender] += amountToDepositAfterFee;
     }
```

**Why it stops the exploit.** The same `run()` still deposits 10000 YLD at 8000 bps, still records 8000, and `withdrawAll` still returns 8000. During `_deposit` the 2000 YLD residual is transferred to `0xBEEF`. After deposit the proxy balance is 0, and after the full withdraw it is still 0. The Playground profit measure (YLD left on the proxy) is 0.

**Provenance.** MixBytes recommended forwarding the residual to the treasury. P2P.org shipped that in [commit b7b2a4f](https://github.com/p2p-org/p2p-lending-proxy/commit/b7b2a4ff5b321afa7d9edaddf62953411eab8ff0): `_deposit` computes `erc20FeeAmount = actualAmount - amountToDepositAfterFee` and `safeTransfer`s it to `i_p2pTreasury`. This reduction has no treasury field, and `Exploit` still deploys `P2pYieldProxy(token, underlying, bps)`, so the patched copy adds a constant treasury at the same `0xBEEF` address the PoC's `P2pYieldProxyFixed` control already uses. The same commit also added emergency withdraw helpers for a separate finding; those are omitted here.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por.sol](patch/src/test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por.sol); [test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por_patch.sol](test/56810-locked-residual-token-amounts-on-deposit-mixbytes-none-p2por_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_locks_residual` (control, original code) | PASS: 8000 forwarded and withdrawn; 2000 YLD still on the proxy |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: 8000 withdrawn; proxy holds 0; treasury holds 2000 |
| `test_patched_depositAndWithdrawStillWork` (honest deposit) | PASS: 8000 bps deposit/withdraw leaves 2000 on the treasury; 10000 bps withdraws the full 10000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same deposit and withdraw against the fixed proxy. "Go to the fix" stops on the residual transfer to the treasury.

