# Cork: early redeem sells CT and burns LP with zero minimums

> **Vulnerability classes:** `vuln/defi/slippage` · `vuln/defi/sandwich-attack`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Vault receives 150 RA instead of 1,500. Sandwich keeps 1,459.459 CT |
| **Vulnerable contract** | `Vault.redeemEarly` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `removeLiquidity` minimums and `swapExactTokensForTokens` `amountOutMin` are 0 |

## TL;DR

`redeemEarly` burns the vault's RA/CT LP with `amountAMin` and `amountBMin` of 0, then sells the CT it received with `amountOutMin` 0. Both calls use `block.timestamp` as the deadline. A swap of 18,000 CT moves a 2,000/2,000 pool to 200 RA and 20,000 CT. The vault owns half the LP and comes back with 150 RA. The same redemption on the unskewed pool returns 1,500 RA. The attacker swaps the RA back and finishes 1,459.459 CT ahead.

## Background

Sherlock contest 2024-08-cork-protocol, issue 66, judged valid. `VaultLib.__liquidateUnchecked` calls `removeLiquidity` with minimums 0. `_redeemCtDsAndSellExcessCt` calls `swapExactTokensForTokens` with `amountOutMin` 0. The protocol later fixed the slippage parameters. This reduction keeps both zero-minimum calls and a constant-product pool with no fee, so the integer result is exact.

## The vulnerable code

```solidity
// @> VULN: amountAMin and amountBMin are 0, and the deadline is block.timestamp
(uint256 raAmt, uint256 ctAmt) =
    router.removeLiquidity(address(ra), address(ct), lp, 0, 0, address(this), block.timestamp);
// @> VULN: amountOutMin is 0, so the CT sale accepts any RA out
raAmt += router.swapExactTokensForTokens(ctAmt, 0, path, address(this), block.timestamp)[1];
```

Quoted from the contest at `VaultLib.sol` lines 282 and 345 of commit `db23bf67e45781b00ee6de5f6f23e621af16bd7e`.

## Root cause

The vault's own redemption accepts whatever the pool returns. A trade that lands immediately before it sets that return.

## Preconditions

- The pool starts at 2,000 RA and 2,000 CT, with 2,000 LP.
- The vault holds 1,000 LP. Another LP holder keeps the other half, so the vault does not empty the pool before the CT sale.
- The attacker starts with 18,000 CT.

## Attack walkthrough

1. The attacker sells 18,000 CT and receives 1,800 RA. Reserves are 200 RA and 20,000 CT.
2. The vault burns 1,000 LP with minimums 0. It receives 100 RA and 10,000 CT.
3. It sells that 10,000 CT with `amountOutMin` 0 and receives 50 RA. Total RA is 150.
4. The attacker sells the 1,800 RA back into the pool and receives 19,459.459 CT.
5. Net CT profit is 1,459.459459459459459459.
6. The control redeems the same vault on a fresh 2,000/2,000 pool and receives 1,500 RA.

## Diagrams

```mermaid
flowchart TD
    A["Pool is 2000 RA and 2000 CT and the vault holds half the LP"] --> B["Attacker sells 18000 CT and takes 1800 RA"]
    B --> C["VULN redeemEarly burns LP with minimums of 0"]
    C --> D["Vault receives 100 RA and 10000 CT"]
    D --> E["VULN the CT sale uses amountOutMin 0 and returns 50 RA"]
    E --> F["Vault total is 150 RA instead of 1500"]
    F --> G["Attacker swaps the RA back and keeps 1459.459 CT"]
    A --> H["Control redeems the unskewed pool"]
    H --> I["Control vault receives 1500 RA"]
```

## Impact

The vault's early redeem returns 150 RA instead of 1,500 RA. The missing 1,350 RA is the value the sandwich extracts. The attacker's CT balance rises by 1,459.459459459459459459. That CT came out of the vault's sale into the skewed pool. The unskewed control returns 1,500 RA and no attacker profit.

## Remediation

Pass the preview's minimum RA and CT into `removeLiquidity` and `swapExactTokensForTokens`, and pass a deadline that is not `block.timestamp`. That is the fix the contest recommended and the team applied in Cork pull 76, aside from the deadline item they left open.

## Fix

**Revert early redeem when RA is below the issuance preview.** `redeemEarly` still calls `removeLiquidity` and `swapExactTokensForTokens` with minimums of 0. After both calls it requires the RA received to be at least the amount that same LP returns against the reserves `seed` stored in `issuedRa`. `issuedRa` is appended on `Pool` and latched on the first `seed`. `redeemEarly()` keeps its signature. This is the check Cork shipped in [PR 69](https://github.com/Cork-Technology/Depeg-swap/pull/69).

```diff
     mapping(address => uint256) public lpOf;
+    uint256 public issuedRa;

         lpOf[market] = raReserve / 2;
+        if (issuedRa == 0) {
+            require(ctReserve == raReserve, "issued");
+            issuedRa = raReserve;
+        }

             // FIX: pass amountOutMin from the preview and a deadline ahead of this block.
         }
+        // Cork checks the RA received after both router calls. The floor is this LP
+        // priced against the reserves seed recorded, which a redeem preview would have quoted.
+        uint256 issued = pool.issuedRa();
+        uint256 minRa = lp + (lp * (issued - lp)) / issued;
+        require(raAmt >= minRa, "InsufficientOutputAmount");
         raGot = raAmt;
```

**Why it stops the exploit.** The sandwich moves the pool to 200 RA and 20,000 CT before `redeemEarly`. The router calls then return 100 RA from the LP burn and 50 RA from the CT sale, 150 RA in total. The floor for the vault's 1,000 LP against the recorded 2,000/2,000 reserves is 1,500 RA. `run()` reverts with `InsufficientOutputAmount`, and the burn, the sale and the front-run roll back. The vault still holds 1,000 LP, `raGot` is 0, and the attacker still holds 18,000 CT. The same redeem on a fresh 2,000/2,000 pool returns 1,500 RA and passes the check.

**Provenance.** Cork [PR 69](https://github.com/Cork-Technology/Depeg-swap/pull/69) checks the RA received after the AMM calls and reverts `InsufficientOutputAmount` when it is below the caller's `amountOutMin`. The router minimums stay 0. [PR 76](https://github.com/Cork-Technology/Depeg-swap/pull/76) later passes a caller deadline into those router calls. This model's router ignores its deadline argument, and the demonstrated sandwich is a single transaction, so the patch is the RA check. `redeemEarly()` takes no `amountOutMin`, and the PoC's caller is the attacker, so the floor is the issuance preview: the RA this LP returns at the 1:1 reserves `seed` recorded, which is the control redeem of 1,500 RA. `issuedRa` latches on the first `seed`. The Remediation section describes preview minimums passed into the router calls and says the deadline was left open. The shipped slippage fix is the post-swap check in PR 69, and PR 76 is what adds the deadline.

**Verified with Foundry.** The patched copy is [patch/src/test/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu.sol](patch/src/test/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu.sol). [test/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu_patch.sol](test/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu_patch.sol) runs the same `Exploit` against it.

```bash
cd 41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_slippage_redeems_150_ra` (control, original code) | PASS: vault receives 150 RA; attacker CT is 19,459.459459459459459459, profit 1,459.459459459459459459 |
| `test_control_unskewed_redeem_returns_1500_ra` (original code) | PASS: the unskewed redeem returns 1,500 RA |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsufficientOutputAmount`; vault LP stays 1,000, `raGot` stays 0, attacker CT stays 18,000 |
| `test_patched_unskewedRedeemReturns1500Ra` (honest redeem) | PASS: the unskewed redeem returns 1,500 RA and the other LP holder keeps 1,000 LP |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `InsufficientOutputAmount` check, where 150 RA is below the 1,500 RA floor.

## How to reproduce

```bash
cd 41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu_exp
forge test -vv
```

`test_exploit_zero_slippage_redeems_150_ra` asserts 150 RA to the vault and the CT profit above. `test_control_unskewed_redeem_returns_1500_ra` asserts 1,500 RA. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41475-h-1-lack-of-slippage-protection-leads-to-loss-of-protocol-fu.md
- Sherlock issue 66: https://github.com/sherlock-audit/2024-08-cork-protocol-judging/issues/66
- Blamed lines: https://github.com/sherlock-audit/2024-08-cork-protocol/blob/db23bf67e45781b00ee6de5f6f23e621af16bd7e/Depeg-swap/contracts/libraries/VaultLib.sol#L282
