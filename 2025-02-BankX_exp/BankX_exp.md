# BankX Router — `swapXSDForETH` Reentrancy (BSC focus)

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/incorrect-state-transition

> **Reproduction:** Foundry PoC in [this project folder](.) — ONLINE BSC archive fork.
> Verbose run: [output.txt](output.txt). Router source: [sources/Router.sol](sources/Router.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$43K** across BSC + ETH + Optimism |
| **Vulnerable contract** | BankX `Router` — [`0xaadae9117df8b5d584378a41a105cc4862a16e99`](https://bscscan.com/address/0xaadae9117df8b5d584378a41a105cc4862a16e99#code) (BSC) |
| **XSD/WETH pool** | [`0x8a4e0e2a778df8ce4ea5d5108fffe690cc9ae07a`](https://bscscan.com/address/0x8a4e0e2a778df8ce4ea5d5108fffe690cc9ae07a) |
| **XSD** | [`0x39400e67820c88a9d67f4f9c1fbf86f3d688e9f6`](https://bscscan.com/address/0x39400e67820c88a9d67f4f9c1fbf86f3d688e9f6) |
| **Attacker EOA (BSC)** | [`0x867aa2a2667060096d0f108ddfa3367caca9fd34`](https://bscscan.com/address/0x867aa2a2667060096d0f108ddfa3367caca9fd34) |
| **Attack contract (BSC)** | [`0xab50cfdab8484e15fee82852c08eec135ac00e4c`](https://bscscan.com/address/0xab50cfdab8484e15fee82852c08eec135ac00e4c) |
| **Attack txs** | [BSC](https://bscscan.com/tx/0xe808330b8ddc2f7c6164743c210c9e1975de87c1949c6353d98f2d39e4dde182) · [ETH](https://etherscan.io/tx/0xcec091760cac239afb912396b53f778a3710d14ab05ca810c285fe31fa70ede6) · [OP](https://optimistic.etherscan.io/tx/0xe1a3d0ddce6a075ee424fe0d0b87b465b363c2f26ca855b646296058f89b0c31) |
| **Chain / block / date** | BSC / **46,433,152** (fork 46,433,151) / Feb 8, 2025 |
| **Bug class** | ETH refund before XSD burn + full `amountInMax` transfer |

---

## TL;DR

`swapXSDForETH` pulls **`amountInMax` XSD** into the pool (not the quoted amount), swaps WETH out,
unwraps, and **`safeTransferETH`s to `msg.sender` before `burnpoolXSD(amountInMax/10)`**.

A contract attacker reenters on `receive()` while `pid_controller` still has `pricecheck=true`
(setPriceCheck runs only after the outer body), performing additional swaps against a desynced pool
and burning large XSD from the pool balance.

PoC: `priceCheck()` → wait `block_delay` (2) → reentrant `swapXSDForETH` → **7 BNB** out
(5 primary + 2 reentered) with `reenterCount=2`.

---

## Vulnerable code

```solidity
function swapXSDForETH(uint amountOut, uint amountInMax, uint deadline) external ... {
    (uint reserveA, uint reserveB, ) = IXSDWETHpool(XSDWETH_pool_address).getReserves();
    uint amounts = BankXLibrary.quote(amountOut, reserveB, reserveA);
    require(amounts <= amountInMax, 'BankXRouter: EXCESSIVE_INPUT_AMOUNT');
    TransferHelper.safeTransferFrom(xsd_address, msg.sender, XSDWETH_pool_address, amountInMax);
    IXSDWETHpool(XSDWETH_pool_address).swap(0, amountOut, address(this));
    IWBNB(WETH).withdraw(amountOut);
    TransferHelper.safeTransferETH(msg.sender, amountOut); // ← reentrancy
    if (... ) {
        XSD.burnpoolXSD(amountInMax/10); // ← after external call; uses full amountInMax
    }
}
```

---

## Fix

**Consume the price check before the swap body runs.** In the Router's `blockDelay` modifier,
`pid_controller.setPriceCheck(msg.sender)` moves from after `_;` to before it, so the caller's
`pricecheck` flag is cleared before `swapXSDForETH` (or any other `blockDelay` swap) sends BNB
out. Two lines swap places; storage layout, the external interface and `swapXSDForETH` itself
are unchanged.

```diff
     modifier blockDelay(){
         require(((pid_controller.lastPriceCheck(msg.sender).lastpricecheck+(block_delay)) <= block.number) && (pid_controller.lastPriceCheck(msg.sender).pricecheck), "ROUTER:BLOCKDELAY");
+        pid_controller.setPriceCheck(msg.sender); // consume the price check before the swap body runs
         _;
-        pid_controller.setPriceCheck(msg.sender);
     }
```

**Why it stops the exploit.** `blockDelay` is meant to allow one swap per `priceCheck()`, but the
original modifier only spent the price check after the body, and the body's
`safeTransferETH(msg.sender, amountOut)` hands control to the caller first. The attacker's
`receive()` re-entered `swapXSDForETH` while its flag was still `true` and got a second swap
(5 + 2 BNB for 2 × 200,000 XSD) in the same price check, against the pool before the outer
`burnpoolXSD`. With the fix the flag is already `false` when the refund runs, so the re-entrant
call reverts with `ROUTER:BLOCKDELAY`. The attacker's `try/catch` swallows that, it holds only
the 5 BNB of its one allowed swap, and its own `require(... > 5 BNB)` reverts the whole attack:
0 BNB out, the pool's WBNB reserve unchanged. The refund still precedes the burn, but that
ordering no longer matters for this attack: moving the burn above the refund on its own would
not have been enough, because the flag would still be `true` during the refund.

**Provenance.** TenArmor's [alert](https://x.com/TenArmorAlert/status/1888141223094821215)
attributes the BSC/ETH/Optimism loss to reentrancy in `Router.swapXSDForETH`. No BankX
post-mortem, fix commit or fixed Router redeploy was found, so the code change is ours: the
modifier's existing effect moved before the external interaction (Checks-Effects-Interactions),
with no new reentrancy lock or storage.

**Verified with Foundry.** The patched source ([patch/src/contracts/UniswapFork/Router.sol](patch/src/contracts/UniswapFork/Router.sol))
is compiled with the on-chain contract's exact compiler settings (solc 0.8.21) and etched over
the live Router at the fork block ([patch/runtime/](patch/runtime/0xaadae9117df8b5d584378a41a105cc4862a16e99.hex)).
[test/BankX_patch.sol](test/BankX_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2025-02-BankX_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_reentrantSwapOverExtracts` (control, original code) | PASS: attacker gets 7 BNB for 400,000 XSD (two swaps in one price check), `reenterCount` 2, pool pays out 7 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `did not over-extract BNB via reentrancy`; attacker 0 BNB, 500,000 XSD untouched, pool WBNB reserve unchanged |
| `test_patched_reentrantSwapRefused` (same attack without its final checks) | PASS: the re-entrant swap reverts with `ROUTER:BLOCKDELAY`; only the outer swap runs (5 BNB for 200,000 XSD) |
| `test_patched_honestSwapStillWorks` (swaps still work) | PASS: price check, wait, swap 1 BNB; a second swap without a new price check reverts `ROUTER:BLOCKDELAY`; after a new price check it works again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Router. "Go to the fix" stops on the `blockDelay` check that
refuses the re-entrant swap.

---

## PoC notes

```bash
BSC_RPC_URL=https://bsc-mainnet.public.blastapi.io forge test --match-contract BankX_exp -vv
```

- Requires PID `priceCheck()` then `vm.roll(+block_delay)`.
- ONLINE only (no anvil_state).
- Demonstrates reentrancy multi-swap; live attack optimized amounts across 3 chains.

---

## References

- TenArmor: https://x.com/TenArmorAlert/status/1888141223094821215
