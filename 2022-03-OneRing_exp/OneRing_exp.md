# OneRing Finance Exploit — Missing Reentrancy Guard + Under-priced `depositSafe`

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | ~$1.45M USDC (the PoC extracts 1,526,751,528,201 = ~1.526M USDC) |
| **Vulnerable contract** | OneRing `Vault` — `0x4e332D616b5bA1eDFd87c899E534D996c336a2FC` (Fantom) |
| **Flash source** | USDC/wAnyRING Uniswap-V2-style pair — `0xbcab7d083Cf6a01e0DdA9ed7F8a02b47d125e682` |
| **Chain / block / date** | Fantom / 34,041,499 / Mar 2022 |
| **Bug class** | Reentrancy + accounting flaw — `depositSafe(amount, asset, minOut)` mints vault shares on a flash-deposit, then `withdraw()` redeems them before the vault's oracle/rounding accounting catches up, letting a flash-borrowed deposit be withdrawn for more than deposited. |

---

## TL;DR

OneRing's vault priced shares from a "strategy total value" oracle rounded/computed per-epoch. The
`depositSafe`/`withdraw` pair had no reentrancy lock, so within a single flash-loan callback the
attacker could:

1. `pair.swap(80M USDC, …)` — flash-borrow 80,000,000 USDC.
2. In `hook`: `usdc.approve(vault, max)`; `vault.depositSafe(amount, USDC, 1)` — mints vault shares.
3. **Immediately** `vault.withdraw(shares, USDC)` — redeems, but the vault's share-price (derived from
   the just-deposited amount and its rounding) credits slightly more than was deposited.
4. Repay the flash loan (`amount0/9999*10000 + 10000`) and keep the surplus.

`After exploit, USDC balance of attacker: 1526751528201` (~1.526M USDC).

---

## Root cause

A **flash-loan-friendly deposit/withdraw without reentrancy guard or settlement-epoch gating**. The
share price was computed from the vault's current holdings *including* the just-flashed deposit, and the
withdraw in the same transaction captured the inflated/redemption difference. OneRing allowed same-tx
deposit→withdraw (no lockup, no `nonReentrant`), which is the textbook prerequisite for this class of
vault drain.

Contributing factors:
- `minOut = 1` on deposit accepted any (even 0) mint, hiding the rounding issue.
- No settlement/epoch boundary between deposit and withdraw, so a single tx can do both.
- Flash-loanable capital (the Uniswap pair) supplies the deposit.

---

## Preconditions

- A flash source for the deposit token (USDC pair here).
- The vault permits same-transaction deposit + withdraw with no reentrancy/lockup.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant P as USDC pair
    participant V as OneRing Vault

    A->>P: swap(flash 80M USDC)
    P-->>A: USDC (→ hook)
    A->>V: depositSafe(80M, USDC, 1) → mint shares
    A->>V: withdraw(shares, USDC)  ⚠️ no guard, accounting lag → +surplus
    A->>P: repay flash + fee
    Note over A: +1.526M USDC
```

```mermaid
flowchart TD
    D["depositSafe(amount) → shares"] --> W["withdraw(shares) same-tx, no nonReentrant"]
    W --> AC["share price from inflated holdings → redeem > deposit"]
    AC --> RP["repay flash, keep surplus"]

    style W fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style RP fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **`nonReentrant`** on `deposit`/`depositSafe`/`withdraw`.
2. **Settlement epochs**: a deposit cannot be withdrawn until the next epoch/round (or with a delay),
   so same-tx deposit→withdraw is impossible.
3. **Don't price shares from instantaneous holdings** that include an unconfirmed deposit; use a
   committed balance snapshot updated at epoch boundaries.
4. **Enforce `minOut`/`maxOut` sanity** and reject 0/1 dust outputs.

---

## Fix

**Value the strategies' stablecoin LP at 2·sqrt(reserve0·reserve1) instead of reserve0 + reserve1.**
The vault does not price OShare itself: `getSharePrice()` and `withdraw()` use
`balanceWithInvested()`, which is `MultiStrategy.investedBalanceInUSD()`, the sum of each
sub-strategy's `getUSDBalanceFromUnderlyingBalance(lpBalance)`. That function took the strategy's
share of both reserves of its Uniswap-V2 stablecoin pair and added them up at $1 each. The fix
returns `2 * sqrt(amount0 * amount1)` instead (both amounts scaled to 18 decimals), via a small
internal `_sqrt` helper. Nothing else changes: no storage, no external interface. The same
`MasterChefBaseStrategy` code is compiled into all three funded sub-strategies (Spooky MAI/USDC,
Spirit FRAX/USDC, Spirit MIM/USDC), so the same hunk is applied to each:

```diff
             uint256 _token1Unit = uint256(10) **
                 uint256(ERC20(_token1).decimals());
 
-            _amount =
-                _amount0.mul(_vaultUnit).div(_token0Unit) +
-                _amount1.mul(_vaultUnit).div(_token1Unit);
+            // fair LP value at $1 per token: 2 * sqrt(x * y), not x + y (a swap cannot lower x * y)
+            _amount = _sqrt(
+                _amount0.mul(_vaultUnit).div(_token0Unit).mul(
+                    _amount1.mul(_vaultUnit).div(_token1Unit)
+                )
+            ).mul(2);
+        }
+    }
+
+    function _sqrt(uint256 y) internal pure returns (uint256 z) {
+        if (y > 3) {
+            z = y;
+            uint256 x = y / 2 + 1;
+            while (x < z) {
+                z = x;
+                x = (y / x + x) / 2;
+            }
+        } else if (y != 0) {
+            z = 1;
         }
     }
```

**Why it stops the exploit.** There is no reentrancy in this attack: `depositSafe()` and
`withdraw()` are two ordinary calls in a row. The profit comes from the LP price. Each strategy
swaps half of its slice of the 80M USDC into its own pair and adds liquidity, leaving the pools
heavily skewed toward USDC; in a constant-product pair that swap raises `x + y` while `x * y` only
grows by the fee. On the original code the new LP is therefore overvalued: the deposit mints
41,965,511 OShare (24,883,526 with the fix), so the attacker's shares claim more than the LP it
added, and the same-transaction `withdraw()` pays out 81,534,752.34 USDC, taking other OShare
holders' LP with it (the vault's invested balance falls from 4,448,686 to 2,809,139 USD). With
fair pricing the deposit is credited at what the LP is worth at $1 per token and the
withdraw returns 79,926,181.58 USDC, less than the 80,008,000.81 owed to the flash-swap pair, so
the repayment fails with `WERC10: transfer amount exceeds balance` and the whole transaction
reverts. Even with the attacker's own 80M USDC (no loan to repay), the round trip loses about
73,818 USDC instead of gaining 1.5M. At rest the pools are balanced and the two formulas agree:
the patched share price is 1.062757 against 1.062759 originally.

**Provenance.** [Fairyproof's analysis](https://fairyproof.substack.com/p/fairyproofs-analysis-of-the-attack-on-onering-finance-94d25b66f63c)
identifies `getUSDBalanceFromUnderlyingBalance`'s sum-of-reserves LP price as the bug and
recommends Alpha Homora's fair LP token pricing;
[SlowMist's post-mortem](https://slowmist.medium.com/post-mortem-analysis-of-onering-incident-d6166354e46e)
likewise says OShare was priced from the pair's reserves. OneRing paused its vaults and we found no
published fix commit or fixed redeploy, so the code is ours: the fair-pricing formula
`2 * sqrt(r0 * r1 * p0 * p1)` with `p0 = p1 = $1`, the same $1-per-stablecoin assumption the
original sum already made. The two other sub-strategies (Spooky TUSD/USDC, Spirit DAI/USDC)
contain the same function but hold no LP at the fork block and receive no USDC in the attack, so
they are left unpatched here; a production fix would update them too. Note that the root cause
above differs from the write-up's earlier sections: the loss does not come from a missing
`nonReentrant` guard or from rounding (a reentrancy guard would not stop two sequential calls),
but from the manipulable LP valuation.

**Verified with Foundry.** The Playground has no Patched mode for this page: the vault and its
strategies have no source in the Playground bundle (FTMScan is offline and Etherscan V2 does not
serve Fantom), so this patch is checked in Foundry only. The three sub-strategy implementations
are verified on FTMScan; [patch/src/](patch/src/SpiritFantomMimUsdcStrategy.sol) holds those
verified sources as mirrored by
[smart-contract-sanctuary-fantom](https://github.com/tintinweb/smart-contract-sanctuary-fantom),
with the fix applied. [patch/build-runtime.py](patch/build-runtime.py) reverse-applies
[patch/fix.diff](patch/fix.diff), shows that each original source recompiles (solc 0.6.12,
optimizer 200 runs) to exactly the implementation runtime in the fork state (metadata hash
excluded), and writes the patched runtimes to
[patch/runtime/](patch/runtime/0x511843eaff1550207950c728f3e8c989f5f50a2a.hex).
[test/OneRing_patch.sol](test/OneRing_patch.sol) etches them over the three implementations and
runs the PoC's attack against both versions:

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2022-03-OneRing_exp --match-path test/OneRing_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_flashDepositWithdrawDrainsVault` (control, original code) | PASS: attacker keeps 1,526,751.528201 USDC; vault invested balance 4,448,686 → 2,809,139 USD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `WERC10: transfer amount exceeds balance`; attacker gets 0, OShare supply, invested balance and share price unchanged |
| `test_patched_selfFundedRoundTripNoProfit` (80M USDC of the attacker's own) | PASS: 80,000,000 USDC in, 79,926,181.58 out; vault invested balance not reduced |
| `test_patched_sharePriceUnchangedAtRest` (honest pricing) | PASS: invested balance 4,448,680 vs 4,448,686 USD, share price 1.062757 vs 1.062759 (within 0.1%) |
| `test_patched_depositAndWithdrawStillWork` (honest user) | PASS: `deposit()` 10,000 USDC mints 9,400.16 OShare; `withdraw()` returns 9,962.70 USDC |

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-OneRing_exp --mt testExploit -vvvvv
```

- RPC: Fantom archive (block 34,041,499). `foundry.toml` uses `fantom-mainnet.public.blastapi.io`.
- Result: `[PASS] testExploit()` — `After exploit, USDC balance of attacker: 1526751528201` (~$1.526M).

---

*Reference: OneRing Finance flash-deposit reentrancy, Fantom, Mar 2022 (~$1.45M).*
