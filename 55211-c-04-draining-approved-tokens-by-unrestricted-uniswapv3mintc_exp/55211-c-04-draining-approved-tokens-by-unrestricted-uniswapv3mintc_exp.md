# Burve's mint callback pulls any approved balance into the pool

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/access-control/missing-modifier
>
> **Reproduction:** self-contained Foundry PoC, no fork and no cheatcodes. Full trace: [output.txt](output.txt). Synthetic: [test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.sol](test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker receives the victim's 1000 TK0 and 250 TK1 |
| **Protocol** | Burve |
| **Vulnerable contract** | `Burve.uniswapV3MintCallback` |
| **Bug class** | Callback with no caller check spends a third party's approval |
| **Finding** | Pashov Audit Group — Burve security review, 2025-01-29 · C-04 · #55211 |
| **Report** | [Burve-security-review_2025-01-29.md](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.md) |
| **Audited code** | [itos-finance/Burve @ f059776](https://github.com/itos-finance/Burve/tree/f0597768fee2d00c17429941f4721475e1ca5723) |
| **Compiler** | solc 0.8.27, Cancun, via IR |

Audit finding, not an on-chain incident. The callback body is the report's function. The pool skim only collects a payment that was not tied to a minted position.

## TL;DR

`uniswapV3MintCallback` decodes `source` from caller data and `transferFrom`s both tokens from that address into the pool. It never checks `msg.sender == pool`. Anyone can pass a victim who has approved Burve. Here that moves 1000 TK0 and 250 TK1 from the victim to the pool, and the attacker withdraws them. If only the pool may call, the same call reverts and the victim keeps both balances.

## The vulnerable code

```solidity
function uniswapV3MintCallback(uint256 amount0Owed, uint256 amount1Owed, bytes calldata data) external {
    address source = abi.decode(data, (address));
    // @> VULN: no check that msg.sender is the pool, so any caller pulls `source`'s approved tokens
    TransferHelper.safeTransferFrom(token0, source, address(pool), amount0Owed);
    TransferHelper.safeTransferFrom(token1, source, address(pool), amount1Owed);
}
```

The control adds `if (msg.sender != address(pool)) revert NotPool();` before the decode.

## Root cause

Uniswap calls this callback on the minting contract, and the pool is the only caller that should be able to name `amount0Owed` and `amount1Owed`. Without that check, `source` and the amounts are attacker-controlled, and the victim's existing approval is the only permission the transfer needs.

## Preconditions

- The victim has approved Burve for token0 and token1 (a hanging approval).
- The victim holds 1000 TK0 and 250 TK1.
- The attacker is not the pool.

## Attack walkthrough

1. Fund the victim and have them approve Burve.
2. The attacker calls `uniswapV3MintCallback(1000e18, 250e18, abi.encode(victim))`.
3. Both `safeTransferFrom` lines pull the victim's tokens into the pool.
4. No position was minted, so `pool.skim` sends that balance to the attacker.
5. [output.txt](output.txt): `HARM attacker token0: 1000000000000000000000`, `HARM attacker token1: 250000000000000000000`, `HARM victim token0: 0`.

## Control

The same call from a non-pool account reverts. [output.txt](output.txt): `CONTROL victim token0: 1000000000000000000000`, `CONTROL victim token1: 250000000000000000000`. The caller receives nothing.

## Diagrams

```mermaid
flowchart TD
    A["Victim approves Burve and holds both tokens"] --> B["Attacker calls uniswapV3MintCallback"]
    B --> C["data decodes to the victim"]
    C --> D["No check that the caller is the pool"]
    D --> E["transferFrom pulls TK0 and TK1 into the pool"]
    E --> F["Attacker skims the pool and holds both amounts"]
    F --> G["Control reverts unless the caller is the pool"]
    G --> H["Victim keeps 1000 TK0 and 250 TK1"]
```

## Impact

Any account that has approved Burve can be drained up to that approval, into the pool, by an arbitrary caller. In this reduction the victim loses 1000 TK0 and 250 TK1, and the attacker receives both. The report rates that a direct loss of funds.

## Remediation

Revert unless `msg.sender` is the pool. That is the control.

## Fix

**Revert uniswapV3MintCallback unless the caller is the pool.** `uniswapV3MintCallback` reverts with `UniswapV3MintCallbackSenderNotPool` when `msg.sender` is not the pool, before it decodes `data`. The storage layout and the function signature stay the same. This is the fix Burve shipped ([commit a2a6cc1](https://github.com/itos-finance/Burve/commit/a2a6cc139536df46bfbc3de1056777c18fb27d58)).

```diff
     Pool public pool;

+    /// Thrown during the uniswapV3MintCallback if the msg.sender is not the pool.
+    /// Only the uniswap pool has permission to call this.
+    error UniswapV3MintCallbackSenderNotPool(address sender);
+
     constructor(address _token0, address _token1, Pool _pool) {
         token0 = _token0;
         token1 = _token1;
         pool = _pool;
     }

     function uniswapV3MintCallback(uint256 amount0Owed, uint256 amount1Owed, bytes calldata data) external {
+        if (msg.sender != address(pool)) {
+            revert UniswapV3MintCallbackSenderNotPool(msg.sender);
+        }
+
         address source = abi.decode(data, (address));
-        // @> VULN: no check that msg.sender is the pool, so any caller pulls `source`'s approved tokens
         TransferHelper.safeTransferFrom(token0, source, address(pool), amount0Owed);
         TransferHelper.safeTransferFrom(token1, source, address(pool), amount1Owed);
     }
```

**Why it stops the exploit.** `run()` still mints 1000 TK0 and 250 TK1 to the victim, takes the approval, and calls the callback from the exploit. `msg.sender` is the exploit, so the callback reverts with `UniswapV3MintCallbackSenderNotPool`. Neither `safeTransferFrom` runs. The revert rolls the call back, and the attacker's TK0 balance stays 0. Called by the pool, the same function still pays the amounts it is given: 400 TK0 and 100 TK1 move to the pool, and the payer keeps 600 TK0 and 150 TK1.

**Provenance.** Burve added this error and this caller check in [PR 9](https://github.com/itos-finance/Burve/pull/9), commit a2a6cc1, for Pashov C-04. The same check is applied to this reduction's `Burve`. `BurveFixed` in the PoC file is the existing control and is unchanged. `src/single/Burve.sol` on `Dev.20250528` still has this caller check.

**Verified with Foundry.** The patched copy is [patch/src/test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.sol](patch/src/test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.sol). [test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc_patch.sol](test/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc_patch.sol) runs the same `Exploit` against it.

```bash
cd 55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_attacker_receives_victim_tokens` (control, original code) | PASS: attacker holds 1000 TK0 and 250 TK1, victim token0 is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `UniswapV3MintCallbackSenderNotPool`; victim keeps 1000 TK0 and 250 TK1; attacker holds 0 |
| `test_patched_poolCallbackPaysTheOwedAmounts` (pool caller still pays) | PASS: pool receives 400 TK0 and 100 TK1; payer keeps 600 TK0 and 150 TK1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed callback. "Go to the fix" stops on `revert UniswapV3MintCallbackSenderNotPool(msg.sender)`.

## How to reproduce

```bash
cd 55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc_exp
forge test -vv
```

## Sources

- [AuditVault finding 55211](https://github.com/Auditware/AuditVault/blob/main/findings/55211-c-04-draining-approved-tokens-by-unrestricted-uniswapv3mintc.md)
- [Pashov Burve review, 2025-01-29](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md) — C-04
- [itos-finance/Burve @ f0597768fee2d00c17429941f4721475e1ca5723](https://github.com/itos-finance/Burve/tree/f0597768fee2d00c17429941f4721475e1ca5723)
