# Mellow — a permissionless rebalance swaps out the victim NFT

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/missing-check

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_exp.sol](test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the victim's position NFT, backing **1000** USDC, is withdrawn by the attacker and redeemed |
| **Protocol** | Mellow `Core.rebalance` |
| **Vulnerable code** | `if (operatorFlag) _requireAtLeastOperator()` |
| **Bug class** | With the flag clear, any caller can rebalance and the callback chooses the replacement NFT ids |
| **Finding** | Cantina, Kaden — Mellow · id 40578 |
| **Report** | [Cantina Mellow, April 2024](https://cdn.cantina.xyz/reports/cantina_mellow_apr2024.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the.md) |
| **Status** | The report says commit `736eef90` kept the operator flag in use and stopped the callback path that takes the NFT. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`Core.rebalance` checks the operator only when `operatorFlag` is true. The flag is false. The attacker raises the liquidity number on their own NFT from **1** to **1000** so it passes the victim position's `minLiquidity` check. The callback returns the two ids swapped. The victim's managed position now points at the attacker's NFT, which has value **0**. The attacker's position points at NFT **1**, which custodies **1000** USDC. `withdraw` sends that NFT to the attacker, and `redeem` pays the **1000** USDC.

When `operatorFlag` is true and the caller is not an operator, `rebalance` reverts. `run()` does not warp.

## The vulnerable code

```solidity
function rebalance(uint256[] calldata ids, address callback) external {
    if (operatorFlag) {
        require(isOperator[msg.sender], "operator");
    }
    // @> VULN: operatorFlag is false, so the operator check above does not run
    permissionlessRebalances += 1;
    // NFTs are transferred to callback, which returns the replacement ids
}
```

The gate matches `Core.sol` in mellow-alm-toolkit: `if (operatorFlag) _requireAtLeastOperator()`.

## Root cause

The report says that with `operatorFlag == false` an attacker can rebalance positions, pass `minLiquidity` by increasing liquidity on their own NFT, and end holding the victim's position NFT.

## Preconditions

- `operatorFlag` is false.
- Position 0 is the victim's. Its NFT custodies **1000** USDC and its minimum liquidity is **1000**.
- Position 1 is the attacker's. Its NFT has liquidity **1** and value **0**.

## Attack walkthrough

1. `setLiquidity` raises the attacker's NFT liquidity to **1000**. Its USDC value stays **0**.
2. `rebalance` does not check the operator.
3. Both NFTs are sent to the attacker. The callback returns them swapped.
4. The core stores the new ids. The victim position now points at the worthless NFT.
5. The attacker withdraws their position and redeems **1000** USDC.

## Diagrams

```mermaid
flowchart TD
  A["operatorFlag is false"] --> B["Anyone calls rebalance"]
  B --> C["Attacker NFT liquidity is raised to 1000"]
  C --> D["Callback swaps the two NFT ids"]
  D --> E["Victim position points at the worthless NFT"]
  E --> F["Attacker withdraws and redeems 1000 USDC"]
```

## Impact

The victim's **1000** USDC leaves with NFT **1**. Their managed position remains, but it now points at an NFT worth **0**.

## Remediation

Keep `operatorFlag` set so rebalance requires an operator, which is the report's recommendation, and do not let the callback choose an NFT the position does not already control.

## Fix

**Keep the operator flag up so only operators can rebalance.** `Core` now starts with
`operatorFlag = true`, so `rebalance` always runs the operator check. Only that line changes:
the storage layout, the `if (operatorFlag)` gate and the interface stay as they were.

```diff
 contract Core {
     PositionNFT public nft;
-    bool public operatorFlag;
+    bool public operatorFlag = true; // FIX: keep the operator flag up, so rebalance needs an operator
     uint256 public permissionlessRebalances;
     mapping(address => bool) public isOperator;
```

**Why it stops the exploit.** The attack needs the core to send both position NFTs to the
attacker's callback and accept the ids it returns. With the flag up, `rebalance` hits
`require(isOperator[msg.sender], "operator")` first. The attacker's contract is not an operator, so
`run()` reverts with `operator` before any NFT moves. The victim position still points at NFT 1,
the core still holds it, the 1000 USDC stays in custody and the attacker redeems 0.

**Provenance.** The patch takes the first part of Cantina's recommendation ("keep the operator
flag up"; the report also asks for `nonReentrant` on `withdraw` and for rejecting empty
`callbackParams`). Mellow's fix, [commit 736eef90](https://github.com/mellow-finance/mellow-alm-toolkit/commit/736eef90ecfa896b12b5f193e68bf95030eb475e),
gives `withdraw` and `rebalance` the `nonReentrant` modifier but keeps the gate optional
(`if (operatorFlag) _requireAtLeastOperator()`), so it does not keep the flag up by itself. The
report's attack re-enters `withdraw` from an ERC777 hook during `rebalance`. This reduction has
no reentrancy: the attacker withdraws after `rebalance` returns, so a reentrancy guard would not
change this run. The PoC's own `CoreGuarded` control already models the flag-up gate; the patch
applies it to `Core`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the.sol](patch/src/test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the.sol);
[test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_patch.sol](test/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_swaps_the_victim_nft_out` (control, original code) | PASS: 1000 USDC redeemed, victim position now points at NFT 2 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `operator`; victim position keeps NFT 1, 1000 USDC still in custody, attacker has 0 |
| `test_patched_operatorRebalanceAndWithdrawStillWork` (functionality) | PASS: a non-operator is rejected, an operator rebalances both positions, the owners withdraw and redeem 1000 and 5 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the operator check that now reverts.

## How to reproduce

```bash
cd evm-hack-registry/40578-if-operatorflag-false-attacker-can-steal-all-nfts-within-the_exp
forge test -vv
```

## Sources

- AuditVault finding 40578
- Cantina, Mellow, April 2024, `Core.sol`
- mellow-finance/mellow-alm-toolkit `src/Core.sol`, the `if (operatorFlag)` gate, fix noted as commit `736eef90`
