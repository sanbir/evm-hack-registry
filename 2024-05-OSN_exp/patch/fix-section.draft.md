## Fix

**Cap the LP-remove dividend share at the LP the provider actually added.** When liquidity is
removed, `_transfer` used to set the receiver's dividend share to its whole current LP balance,
including LP it had just been handed by a plain transfer. The patched branch takes the smaller of
that balance and the LP the receiver added through the router minus the LP it is removing. Nothing
else changes: same storage layout, same interface, same `DividendTracker`.

```diff
                 uint256 blp = IUniswapV2Pair(uniswapV2Pair).balanceOf(to);
+                // share = LP still held, but never more than LP added minus LP removed
+                uint256 keptLp = _userInfo[to].lpAmount > removeLPLiquidity
+                    ? _userInfo[to].lpAmount - removeLPLiquidity
+                    : 0;
+                if (blp > keptLp) blp = keptLp;
                 _userInfo[to].lpAmount = blp;
                 try lpDividendTracker.setBalance(payable(to), blp) {} catch {}
```

**Why it stops the exploit.** The attack does not rely on the instant payout alone. Its multiplier
is step 5: the attacker's single 53,032 LP position is passed to each of the 100 `Money` helpers in
turn, each helper removes a 35,524-wei sliver, and OSN registers the helper's momentary LP balance
(~53,032 LP) as its dividend share before the LP moves on. One position ends up counted 100 times,
so the helpers hold almost all tracker shares while the attacker's own sells fund the dividends.
With the fix each helper's share is only the dust LP its constructor added (tens of thousands of
wei), and the attacker's own share drops to zero when it removes its liquidity. The sell-tax USDT
from the 10 buy/sell rounds now goes to the real LPs, the helpers' `cc()` calls collect dust, and
the attacker is left short of the 500,259.46 USDT it owes the flash pool: the final repayment
reverts with `BEP20: transfer amount exceeds balance` and the whole transaction is undone.

**Provenance.** Derived; no fix commit, patched redeploy or code-level post-mortem from OSN was
found. The public analyses,
[SlowMist's alert](https://twitter.com/SlowMist_Team/status/1787330586857861564) (the source
DeFiHackLabs cites) and [Verichains' deep dive](https://blog.verichains.io/p/deep-dive-110000-osn-token-exploit),
both blame the reward tracker for not checking the LP hold time or whether the receiver is a
contract; neither describes a fix by the OSN team. The patch instead removes the mechanism the PoC actually uses, a dividend share taken from a
transferable LP balance. The remedies listed under Remediation above would not do that on their
own: without the instant payout in `setBalance` the inflated shares would still be paid out later
by `process()`; a hold time keyed to a holder's first LP add would not stop the real attack, whose
helpers added their dust liquidity in two earlier transactions; an EOA-only rule only spreads the
same LP hand-off over attacker-owned EOAs and several transactions. The `DividendTracker` (created
by OSN's constructor, no separately verified source) is left unchanged.

**Verified with Foundry.** The patched source ([patch/src/OSN.sol](patch/src/OSN.sol)) is compiled
with the on-chain contract's exact compiler settings and etched over the live OSN token at the fork
block ([patch/runtime/](patch/runtime/0x810f4c6ae97bcc66da5ae6383cc31bd3670f6d13.hex)).
[test/OSN_patch.sol](test/OSN_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2024-05-OSN_exp --match-path test/OSN_patch.sol --disable-block-gas-limit -vv
```

`--disable-block-gas-limit` is needed with current Foundry: the attack uses 250-280M gas and the
forked BSC block's gas limit is about 140M. The original `testExploit` needs the flag too.

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: attacker ends with 1,757.965321175890383526 USDT |
| `test_vulnerable_lpHandoffInflatesShare` (control, original code) | PASS: a helper that held a 6,950.64 LP position for one call keeps a 6,950.64 dividend share |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; attacker 0 USDT; tracker USDT, pair USDT and tracker share supply unchanged |
| `test_patched_lpHandoffGivesNoShare` (patched code) | PASS: the same helper's share is 39,115 wei (its own dust LP) |
| `test_patched_addAndRemoveLiquidityTracksShare` (functionality) | PASS: an honest LP adds 6,950.64 LP, removes half, receives its tokens and keeps a share equal to the 3,475.32 LP it still holds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed OSN token. "Go to the fix" jumps to the cap in `_transfer`'s
LP-remove branch, the first time a helper removes its sliver of the borrowed LP.

---

