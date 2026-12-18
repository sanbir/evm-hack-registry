# Movie Token (MT) double-count burn — BSC Mar 2026 ~$242K

<!-- non-defihacklabs -->

## Summary

| Field | Value |
|-------|--------|
| **Date** | 2026-03-10 |
| **Chain** | BSC |
| **Loss** | ~$242K (~381.7 WBNB) |
| **Bug class** | Sell path double-counts into `pendingBurnAmount`; public burn drains pair inventory |
| **Token** | `0xb32979f3A5b426a4A6Ae920f2B391D885Abf4C18` (Movie Token / MT) |
| **Pair** | `0x037E6EB26275DBfE3A5244239BBe973f1A56b449` (MT/WBNB) |
| **LP Mining** | `0x139bd2ECFDE76f5311D7beeb2E05cba6feDE26D6` |
| **Attack tx** | `0xfb57c980286ea8755a7b69de5a74483c44b1f74af4ab34b7c52e733fc62dfca6` @ block **85677691** |

## Root cause

1. On sells, `MT._transfer` delivers net tokens to the pair for the swap **and** adds the same net amount to `pendingBurnAmount` (`PendingBurnRecorded`).
2. Anyone can call `LP_MINING.distributeDailyRewards()` → `MT.extractFromPoolForLpMining` → executes pending burn from the **pair’s** MT balance + `pair.sync()`.
3. Pair MT reserves collapse while WBNB stays → price inflates → attacker dumps remaining MT for nearly all pair WBNB.

## Buy restriction + bypass (required for PoC)

Open buys to arbitrary addresses revert: *“Buying not allowed: tokens can only be obtained through LP mining”*.

Live attacker bypass (reproduced in PoC):

1. Tiny direct `pair.swap` buy to self + seed tiny LP.
2. Large `swapExactTokensForTokensSupportingFeeOnTransferTokens` with **`to = PancakeRouter`** (router is allowed).
3. `removeLiquidityETHSupportingFeeOnTransferTokens` flushes the router’s entire MT balance to the attacker.

Then: pair flash-swap of WBNB repaid with MT (records huge pending burn) → second buy/flush → `distributeDailyRewards` → dump.

## Addresses

| Role | Address |
|------|---------|
| Attacker EOA | `0xDB0901A3254f47c0CE57fFFCE2C730Bc33A1c0e1` |
| Attack contract | `0xDf7eD22d1FA65eAc11A0806b7bb5F35d4A1e957D` |
| Flash (Moolah) | `0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C` |
| Router | `0x10ED43C718714eb63d5aA57B78B54704E256024E` |

## PoC

| Field | Value |
|-------|--------|
| Folder | `2026-03-MovieToken_exp` |
| Test | `test/MovieToken_exp.sol` |
| Fork | BSC block **85677690** |
| RPC | `https://bsc-mainnet.public.blastapi.io` |
| Offline anvil_state | not shipped (ONLINE archive) |

### Run

```bash
unset ETH_RPC_URL FOUNDRY_ETH_RPC_URL
cd 2026-03-MovieToken_exp
forge test --match-contract MovieToken_exp -vv --gas-limit 100000000
```

### Expected

- `Profit WBNB wei: ~381746808261289395927` (~**381.75 WBNB**, matches live ~381.7)

## Fix

**Stop counting sold MT a second time as pending pool burn.** On a taxed sell, `MT._transfer`
still takes the 10% tax and sends the 90% net to the pair, but no longer adds that same net
amount to `pendingBurnAmount` (and no longer emits `PendingBurnRecorded`). Nothing else changes:
`pendingBurnAmount` keeps its storage slot, the interface is the same, and the daily extraction,
the buy restriction and the sell tax work as before.

```diff
 					}
 					
 						// 记录待销毁数量（扣除手续费后的净额，等抽底池时一起销毁）
-						pendingBurnAmount += netAmount;
-						emit PendingBurnRecorded(sender, netAmount);
+					// FIX: netAmount goes to the pair below; do not also add it to pendingBurnAmount
+					// (the daily pool burn would then take the same sold tokens out of the pair again)
 					
 					// 净额转账给Pair（让swap能成功）
 					super._transfer(sender, recipient, netAmount);
```

**Why it stops the exploit.** The attack repays a pair flash swap with ~10M MT. MT treats that as a
sell, delivers the net to the pair and, before the fix, also booked it as pending burn; the public
`distributeDailyRewards()` then burned it back out of the pair (`_executePendingBurn`), leaving 21,000
MT against ~1,201 WBNB, which also switched the sell tax off. With the fix `pendingBurnAmount` stays
0, `_executePendingBurn` returns immediately, and only the routine 1% extraction (67,565 MT) leaves
the pool: it still holds 6.69M MT. The final 10M MT sell is then taxed; the fee processing it triggers
syncs the pair and the router reverts with `PancakeLibrary: INSUFFICIENT_INPUT_AMOUNT`, unwinding the
whole flash loan. It could not have paid anyway: at that point the attacker is 816.88 WBNB down and
even a best-case sale of all its MT at the current reserves fetches 688.31 WBNB. The pair keeps its
384.27 WBNB.

**Provenance.** CertiK's [incident analysis](https://www.certik.com/blog/movie-token-incident-analysis)
names the cause: the sell logic double-counts, sending the net tokens to the pair and adding the same
amount to `pendingBurnAmount`, which `distributeDailyRewards()` later burns from the pair (CertiK also
notes the line's indentation suggests it was not intended). No fix commit, patched redeploy or project
post-mortem was found, so the code change is ours: delete the double-counting write.

**Verified with Foundry.** The patched source ([patch/src/contracts/core/MT.sol](patch/src/contracts/core/MT.sol))
is compiled with the on-chain contract's exact compiler settings (0.8.20, viaIR), immutables carried
over, and etched over the live `MT` at the fork block
([patch/runtime/](patch/runtime/0xb32979f3a5b426a4a6ae920f2b391d885abf4c18.hex)).
[test/MovieToken_patch.sol](test/MovieToken_patch.sol) runs the PoC's `MovieAttacker` against both versions:

```bash
_shared/run_poc.sh 2026-03-MovieToken_exp --match-path test/MovieToken_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker profit 381.7468 WBNB; pair WBNB 384.27 → 2.52 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts; pair keeps 384.27 WBNB and 17,756,516.94 MT, Moolah balance and 0xdead unchanged, no profit |
| `test_patched_attackCannotRecoverCapital` (attack steps 1–7, final sell quoted) | PASS: `pendingBurnAmount` 0 after the flash repayment, pool still 6.69M MT, 816.88 WBNB spent vs 688.31 WBNB best-case from selling all MT |
| `test_patched_honestSellAndDailyExtractionStillWork` (token still works) | PASS: a 1,000 MT sell pays 10% tax, the pair gets 900 MT, the seller gets 0.0194 WBNB, `pendingBurnAmount` stays 0; `distributeDailyRewards()` still moves ~1% of the pool to LP mining |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `MT`. "Go to the fix" stops on the flash repayment's net transfer to
the pair, which is no longer booked as pending burn.

## References

- CertiK: https://www.certik.com/blog/movie-token-incident-analysis
- Defimon: https://x.com/DefimonAlerts/status/2031324036181954842
