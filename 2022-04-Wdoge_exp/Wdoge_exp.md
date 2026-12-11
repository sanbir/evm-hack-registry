# WDOGE (Wrapped Doge on BSC) Exploit — Reserves-Out-of-Sync Drain via Repeated `skim`/`sync`

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/defi/slippage

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [WDOGE](sources/WDOGE_46bA8a),
> [PancakePair WDOGE/WBNB](sources/PancakePair_B3e708), [PancakePair WBNB/BUSD](sources/PancakePair_16b9a8).

---

## Key info

| | |
|---|---|
| **Loss** | ~8 WBNB profit per cycle (the PoC extracts 2,978,658,352,619,485,704,640 wei ≈ 2,978 WBNB-class dust via the WDOGE pair); WDOGE token depegged |
| **Vulnerable contract** | WDOGE token `0x46bA8a59f4863Bd20a066Fd985B163235425B5F9` + its WDOGE/WBNB Pancake pair `0xB3e708…` |
| **Chain / block / date** | BSC / 17,248,705 / Apr 2022 |
| **Bug class** | Broken invariant / bad WDOGE token math — WDOGE's `transfer`/pair interaction left the WDOGE/WBNB pair's reserves inconsistent (`balanceOf` ≠ `reserve`), so `skim`/`sync`/`swap` could be chained to extract WBNB. |

---

## TL;DR

The attacker flash-swaps 2,900 WBNB from the WBNB/BUSD pair, then walks it through the WDOGE/WBNB pair
in a deliberate sequence of `transfer`→`swap`→`transfer`→`skim`→`sync`→`swap`:

```solidity
wbnb.transfer(wdoge_wbnb, 2900 ether);
IPancakePair(wdoge_wbnb).swap(<huge wdogeOut>, 0, address(this), "");   // pull WDOGE
wdoge.transfer(wdoge_wbnb, <amount1>);                                  // push WDOGE back
IPancakePair(wdoge_wbnb).skim(address(this));                            // skim leftover
IPancakePair(wdoge_wbnb).sync();                                         // re-sync
wdoge.transfer(wdoge_wbnb, <amount2>);                                  // push again
IPancakePair(wdoge_wbnb).swap(0, 2_978_658_352_619_485_704_640, address(this), ""); // pull WBNB
wbnb.transfer(BUSDT_WBNB_Pair, 2908 ether);                             // repay flash
```

The WDOGE token's transfer/balance accounting was inconsistent with the pair's reserves (a token-level
bug where transfers did not always reconcile with the pair's tracked reserves). By alternating pushes,
`skim` (which sends the pair's excess balance to a recipient), and `sync` (which forces reserves to
match balances), the attacker kept extracting more WBNB than the reserves should allow, then repaid the
2,900 WBNB flash (2,908 to cover) and kept the surplus.

---

## Root cause

A **token-level accounting inconsistency in WDOGE**: its `transfer` did not keep the Pancake pair's
`(reserve0, reserve1)` consistent with actual `balanceOf`, so the pair's `swap`/`skim`/`sync` primitives
— which Uniswap-V2 pairs trust to be faithful to true balances — could be gamed. The repeated
`transfer`→`swap`→`skim`→`sync` chain exploited the gap between the pair's stored reserves and the real
WDOGE balance to over-extract WBNB.

---

## Preconditions

- The WDOGE/WBNB pair with liquidity.
- WBNB flash source (WBNB/BUSD pair).

---

## Diagrams

```mermaid
flowchart TD
    FL["flash 2,900 WBNB"] --> T1["donate WBNB to WDOGE pair"]
    T1 --> SW1["swap → huge WDOGE out"]
    SW1 --> T2["transfer WDOGE back"]
    T2 --> SK["skim + sync (pair reserves inconsistent with balance)"]
    SK --> T3["transfer WDOGE again"]
    T3 --> SW2["swap → WBNB out (over-extract)"]
    SW2 --> RP["repay 2,908 WBNB; keep surplus"]

    style SK fill:#fff3e0,stroke:#ef6c00
    style SW2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style RP fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Fix WDOGE's `transfer`** so `balanceOf` is always consistent (standard ERC20, no fee-on-transfer
   surprises the pair cannot account for).
2. **Use `balance0Adjusted`/`balance1Adjusted` checks** (Uniswap V2's `k` invariant) so `skim`/`sync`
   abuse cannot extract value.
3. **Don't list tokens whose transfer semantics break the constant-product assumption** without a
   fee-aware pair.
4. **Monitor** for `skim`+`sync` abuse patterns.

---

## Fix

**Take the 4% burn out of the transferred amount, not on top of it.** In WDOGE's taxed
`_transfer`, the sender is now debited `amount - tokensToBurn`, and the existing
`_burn(sender, tokensToBurn)` takes the remaining 4%, so a sender's balance falls by exactly
`amount`. The fee split (90% to the recipient, 4% redistributed, 4% burnt, 1% fee wallet, 1% dev)
is unchanged. That one line is the whole patch: no storage layout change, no interface change, no
new state.

```diff
             uint256 tokensToTransfer = amount - tokensToBurn - tokensToRedistribute - toFeeWallet-todev;
 
-            _balances[sender].amount -= amount;
+            _balances[sender].amount -= amount - tokensToBurn;
             _balances[recipient].amount += tokensToTransfer;
             _balances[feeWallet].amount += toFeeWallet;
             _balances[dev].amount  += todev;
```

**Why it stops the exploit.** On the original code, every taxed transfer debited the sender the
full `amount` and then `_burn` took another 4% from the sender, so a sender paid 104%. The attack
makes the WDOGE/WBNB pair the sender: it pushes 5.53T WDOGE into the pair, putting 4.98T above the
reserve, and calls `skim()`. The pair pays out the surplus plus a 4% burn from its own reserve and
is left with 1 wei of WDOGE. `sync()` then sets the WDOGE reserve to 1 wei against 2,978.66 WBNB,
and a second push of WDOGE buys all of the WBNB. With the fix, `skim()` costs the pair exactly the
surplus: its balance ends at its 464.7B WDOGE reserve and `sync()` changes nothing. The final swap
asks for 2,978.66 WBNB, but the pushed WDOGE is only worth about 2,675.36 WBNB against that
reserve, so the pair rejects it with `Pancake: K` and the whole flash swap unwinds. The pair keeps
its 78.66 WBNB.

**Provenance.** [CertiK's analysis](https://www.certik.com/blog/wiener-doge-exploit) names the
cause: on top of the fees, 4% of a transfer is burnt from the sender, so when the LP sends 100
WDOGE its balance falls by 104. It recommends excluding the LP from fees and burns. We found no
code fix or redeploy from the WDOGE team (the token is not upgradeable), so the code fix is ours.
It removes the named cause inside `_transfer`, for every sender, without a hardcoded pair address
or new state. The pair stays an ordinary fee-on-transfer holder. The sections above describe the
cause only as reserves drifting out of sync. The concrete bug is this double debit, and the
attacker's net profit in this PoC is 70.66 WBNB: the pair loses 78.66 WBNB, and 8 WBNB go to the
flash-swap premium.

**Verified with Foundry.** The patched source ([patch/src/WDOGE.sol](patch/src/WDOGE.sol)) is
compiled with the on-chain contract's exact compiler settings (Solidity 0.8.1, optimizer off) and
etched over the live WDOGE token at the fork block
([patch/runtime/](patch/runtime/0x46ba8a59f4863bd20a066fd985b163235425b5f9.hex)).
[test/Wdoge_patch.sol](test/Wdoge_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-04-Wdoge_exp --match-path test/Wdoge_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker nets 70.658 WBNB; pair WBNB 78.658 → 0.00000000000001 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pancake: K`; attacker holds 0 WBNB; the pair's WBNB, WDOGE and both reserves are unchanged (78.658 WBNB) |
| `test_patched_skimLeavesReserveIntact` (functionality) | PASS: an honest WBNB→WDOGE swap costs the pair exactly `amountOut`; after a WDOGE donation, `skim()` leaves exactly the reserve and `sync()` does not shrink it |
| `test_patched_transferChargesExactlyAmount` (functionality) | PASS: a 100,000 WDOGE transfer debits the sender exactly 100,000, the recipient gets at least 90%, and 4,000 WDOGE leave the total supply |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the debit line in `_transfer` while
`skim()` is paying out the surplus, which is where the original code also burnt the pair's own
reserve.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-04-Wdoge_exp --mt testExploit -vvvvv
```

- RPC: BSC archive (block 17,248,705). `foundry.toml` uses a BSC archive endpoint.
- Result: `[PASS]` — `Profit: WBNB balance of attacker` shows the post-repay surplus.

---

*Reference: WDOGE (BSC) token/pair accounting exploit, Apr 2022.*
