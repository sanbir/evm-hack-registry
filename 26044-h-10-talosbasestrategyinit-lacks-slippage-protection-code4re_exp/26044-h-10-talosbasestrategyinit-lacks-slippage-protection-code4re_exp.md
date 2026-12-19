# Maia DAO — TalosBaseStrategy#init() lacks slippage protection

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_exp.sol](test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.md -->
<!-- date: 2023-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — init hardcodes amount0Min/1Min=0 and skips checkDeviation; sandwich extracts 99+99 of 100+100 deposit |
| **Protocol** | Maia DAO |
| **Finding** | Code4rena · reporter **los_chicos** |
| **Report** | [https://code4rena.com/reports/2023-05-maia](https://code4rena.com/reports/2023-05-maia) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. deposit() has checkDeviation; init() does not.\n2. amount0Min/amount1Min hardcoded to 0.\n3. Price manipulation drains 99% of init deposit.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

init hardcodes amount0Min/1Min=0 and skips checkDeviation; sandwich extracts 99+99 of 100+100 deposit

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.md)
- [Code4rena report](https://code4rena.com/reports/2023-05-maia)
- Reduced synthetic: `test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.sol` (C2 local-deploy)

## Fix

**Check TWAP deviation before the initial mint.** `init()` now runs the `checkDeviation` modifier that `deposit()` already uses. The modifier calls `pool.checkDeviation` with the optimizer's `maxTwapDeviation` (100) and `twapDuration` before the mint. The storage layout and the three-argument signature stay as they are. `amount0Min` and `amount1Min` stay 0 in this reduction.

```diff
-    /// @notice VERBATIM vulnerable init — no checkDeviation, amount0Min/1Min = 0.
+    /// @notice Initial mint. Runs checkDeviation first, the same guard deposit uses.
     function init(uint256 amount0Desired, uint256 amount1Desired, address receiver)
         external
         virtual
+        checkDeviation
         returns (uint256 shares, uint256 amount0, uint256 amount1)
     {
         token0.transferFrom(msg.sender, address(this), amount0Desired);

                 tickUpper: tickUpper,
                 amount0Desired: amount0Desired,
                 amount1Desired: amount1Desired,
-                amount0Min: 0, // @> VULN: hardcoded 0 mins + no checkDeviation on init → sandwich drains deposit
+                amount0Min: 0, // still 0 here; checkDeviation above is what stops this sandwich
                 amount1Min: 0,
                 recipient: address(this),
                 deadline: block.timestamp
             })
         );
-        // FIX: add checkDeviation modifier; pass caller-supplied amount0Min/amount1Min
+        // Caller mins are a separate change. checkDeviation has already run.
         tokenId = _tokenId;
         liquidity = _liquidity;
         shares = uint256(_liquidity);
```

**Why it stops the exploit.** The attack sets `spotTick` to 10000 while the TWAP is 0, then calls `init(100 ether, 100 ether, user)`. `pool.checkDeviation` reverts with `deviation` before the mint. The user still holds 100 T0 and 100 T1, the pool's balance of each token stays 0, and no shares are minted. On the original code that same call extracts 99 T0 and 99 T1 and mints 2 ether of shares.

**Provenance.** Maia confirmed Code4rena H-10 (issue 658) and pointed at branch `577-57-504-658-583-730`, where `init` gained `checkDeviation` ([TalosBaseStrategy.sol](https://github.com/Maia-DAO/eco-c4-contest/blob/577-57-504-658-583-730/src/talos/base/TalosBaseStrategy.sol)). That `init` also takes caller `amount0Min`, `amount1Min` and `deadline`, the slippage-parameter change for issue 577 that shares the branch. This patch applies the `checkDeviation` modifier, which is the mitigation named for H-10 ([issue 658](https://github.com/code-423n4/2023-05-maia-findings/issues/658)). The reduced `init` keeps the three-argument call the exploit already makes. The 10000-tick move fails the TWAP check on its own.

**Verified with Foundry.** The patched copy is [patch/src/test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.sol](patch/src/test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re.sol). [test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_patch.sol](test/26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_patch.sol) runs the same `Exploit` against it.

```bash
cd 26044-h-10-talosbasestrategyinit-lacks-slippage-protection-code4re_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_init_sandwich_drains_deposit` (control, original code) | PASS: 99 T0 and 99 T1 extracted, user shares 2 ether |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `deviation`; user keeps 100 T0 and 100 T1; pool extracts 0; no shares minted |
| `test_patched_initAtFairPriceKeepsDeposit` (honest init) | PASS: spot at the TWAP mints 200 ether shares and the position holds 100 T0 + 100 T1; spot 100 ticks away also mints 200 ether shares and the pool extracts 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `init`. "Go to the fix" stops on `pool.checkDeviation` inside `checkDeviation`, which reverts before the mint.
