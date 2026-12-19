# OpenLeverage `LPool.doTransferOut` — native `transfer` 2300-gas stipend freezes contract lenders' funds

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n.md -->

**AuditVault #42441 (H-01)** — OpenLeverage (Code4rena, 2022-01)

## Root cause

For a WETH money-market pool, `LPool.doTransferOut` unwraps WETH to native ETH
and forwards it with Solidity's `payable.transfer`, which hard-caps the callee
to a **2300-gas stipend**:

```solidity
// openleverage-contracts/contracts/liquidity/LPool.sol
function doTransferOut(address payable to, uint amount, bool convertWeth) internal {
    if (isWethPool && convertWeth) {
        IWETH(underlying).withdraw(amount);
        to.transfer(amount);          // @> 2300-gas stipend
    } else {
        IERC20(underlying).safeTransfer(to, amount);
    }
}
```

Any lender that is a smart contract (a multisig, a vault, a router, another
protocol) whose ETH-receiving path does more than trivial work — e.g. a single
`SSTORE` (~20k gas) — cannot execute inside the 2300-gas stipend. The
`transfer` reverts, and with it the entire `redeem` / `redeemUnderlying` /
`borrow` call. The identical bug exists in `OpenLevV1Lib.doTransferOut`
(`payable(to).transfer(amount)`), which backs `OpenLevV1.closeTrade` and
`liquidate` — so a contract trader's principal-return path can be permanently
bricked as well. The funds stay escrowed in the pool with no way out.

## Real exploit (this PoC)

The PoC deploys the **real audited `LPool`** through the **real `LPoolDelegator`**
Compound-style proxy (both copied verbatim from the contest repo), backed by
OpenLeverage's own test `WETH`, and drives it through the real `mintEth` /
`redeem` path. Two contract lenders each supply **1 ETH**:

1. `CheapLender` (empty `receive()`, fits the 2300-gas stipend) supplies 1 ETH,
   then `redeem`s — **succeeds**, gets its 1 ETH back.
2. `ContractLender` (ordinary `receive()` doing one `SSTORE`, ~20k gas) supplies
   1 ETH, then `redeem`s — the real `doTransferOut` unwraps the WETH and calls
   `to.transfer(amount)`, which runs out of gas in the stipend and **reverts the
   whole redeem**.

**Concrete harm:** the `ContractLender` receives nothing, still holds its
`1e18` unredeemable lTokens, and its **1 ETH (1e18 wei) of WETH is permanently
frozen** in the pool. The Playground scores exactly this — a 1 ETH WETH balance
stranded at the pool address that its rightful owner can never withdraw.

```mermaid
sequenceDiagram
    participant L as ContractLender (smart-contract lender)
    participant P as LPool (WETH pool, via delegator)
    participant W as WETH
    L->>P: mintEth{value: 1 ETH}()
    P->>W: deposit{value: 1 ETH}()
    Note over P: pool holds 1 ETH of WETH, lender holds 1e18 lTokens
    L->>P: redeem(1e18)
    P->>W: withdraw(1 ETH)
    W-->>P: 1 ETH native
    P->>L: to.transfer(1 ETH)  (2300-gas stipend)
    Note over L: receive() needs > 2300 gas -> OOG
    L-->>P: revert
    Note over P: redeem reverts<br/>1 ETH stays frozen in the pool
```

## Reproduce

```bash
_shared/run-poc/run_poc.sh 42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n_exp -vvvvv
```

The Forge test deploys the real `LPool`/`LPoolDelegator`/`WETH`, runs the two
lenders, and asserts the concrete harm: `CheapLender` withdraws its full 1 ETH,
`ContractLender`'s `redeem` reverts, and `weth.balanceOf(pool) == 1 ether`
(the frozen deposit). The trace shows `WETH::withdraw` followed by
`ContractLender::receive` hitting an out-of-gas inside the transfer stipend,
reverting the redeem.

## Fix

**Send WETH-pool ETH with a gas-forwarding call instead of transfer.**
`LPool.doTransferOut` still unwraps WETH, then pays the recipient with
`to.call{value: amount}("")` and `require(success)`. Storage layout and the
external interface are unchanged. This is the fix OpenLeverage shipped
([commit e1993a6](https://github.com/OpenLeverageDev/openleverage-contracts/commit/e1993a6adfd92945fbb5d4b2b1d0ee87de3257a4)).

```diff
     function doTransferOut(address payable to, uint amount, bool convertWeth) internal {
         if (isWethPool && convertWeth) {
             IWETH(underlying).withdraw(amount);
-            to.transfer(amount);
+            (bool success, ) = to.call{value: amount}("");
+            require(success);
         } else {
             IERC20(underlying).safeTransfer(to, amount);
         }
```

**Why it stops the exploit.** The contract lender's `redeem` still unwraps 1 ETH
of WETH, but the payout now forwards the remaining gas instead of the 2300-gas
`transfer` stipend. `ContractLender.receive` (one `SSTORE`) completes, the lender
holds 1 ETH, and the pool's WETH balance is 0. The PoC's
`require(!ok, "redeem should revert for a >2300-gas contract lender")` then
reverts, so the run cannot leave 1 ETH frozen in the pool. `CheapLender` still
redeems its 1 ETH. `redeem`, `redeemUnderlying` and `borrowBehalf` stay
`nonReentrant`.

**Provenance.** Code4rena H-01 recommended a checked low-level call or
OpenZeppelin `Address.sendValue`. OpenLeverage shipped the call form in
[commit e1993a6](https://github.com/OpenLeverageDev/openleverage-contracts/commit/e1993a6adfd92945fbb5d4b2b1d0ee87de3257a4)
(`C4-findings #75`) for both `LPool.doTransferOut` and `OpenLevV1Lib.doTransferOut`.
This PoC only deploys `LPool`, so the patch applies the `LPool` half verbatim
(`require(success)` with no reason string).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n.sol](patch/src/test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n.sol);
[test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n_patch.sol](test/42441-h-01-openlevv1libs-and-lpools-dotransferout-functions-call-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testDoTransferOutFreezesContractLenderFunds` (control, original code) | PASS: `CheapLender` withdraws 1 ETH; `ContractLender`'s `redeem` reverts; 1 ETH of WETH stays in the pool |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `redeem should revert for a >2300-gas contract lender`; the contract lender then redeems 1 ETH and the pool holds 0 WETH |
| `test_patched_contractLenderCanRedeem` (functionality) | PASS: both the empty-receive lender and the `SSTORE` lender mint 1e18 lTokens and redeem 1 ETH each; the pool ends empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on line 652 occurrence 5, the second
`doTransferOut` payout, where the contract lender's redeem now succeeds.
