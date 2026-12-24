# WDOGE (Wiener Doge) Exploit — The Token Burned an Extra 4% From the Sender, and `skim()` Made the Pool Pay It

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/pair-reserve-desync · vuln/defi/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [WDOGE](sources/WDOGE_46bA8a),
> [PancakePair WDOGE/WBNB](sources/PancakePair_B3e708), [PancakePair USDT/WBNB](sources/PancakePair_16b9a8).

---

## Key info

| | |
|---|---|
| **Loss** | The WDOGE/WBNB pool lost all of its **78.66 WBNB** (about $30,000). The attacker kept **70.66 WBNB**; 8 WBNB went to the flash-loan pool as its fee |
| **Vulnerable contract** | WDOGE token [`0x46bA8a59f4863Bd20a066Fd985B163235425B5F9`](https://bscscan.com/address/0x46bA8a59f4863Bd20a066Fd985B163235425B5F9#code) |
| **Victim** | WDOGE/WBNB PancakeSwap pool `0xB3e708a6d1221ed7C58B88622FDBeE2c03e4DB4d` |
| **Chain / fork block / date** | BSC / 17,248,705 / Apr 25, 2022 |
| **Bug class** | Wrong fee math: a transfer of 100 WDOGE costs the sender 104, so a pool that pays out tokens loses more than it recorded |

---

## TL;DR

WDOGE takes a fee of 10% on each transfer. Four of these ten percent are burned. But the code took the burn **twice** from the sender:
once as part of the amount, and once more on top. So whoever sends 100 WDOGE loses **104**.

A PancakeSwap pool is also a sender: it sends WDOGE when someone buys, or when someone calls `skim()`. `skim()` is a public
function that sends out the tokens a pool has *above* its recorded reserve. With WDOGE, the pool paid the extra 4% from its reserve.

1. The attacker borrows 2,900 WBNB with a flash loan and buys WDOGE: the pool sends out 6.64 trillion. It now has 2,978.66 WBNB and 199.18 billion WDOGE.
2. They send 5.53 trillion WDOGE back to the pool, without a swap. After fees, the pool has 4.98 trillion more than its reserve.
3. They call `skim()`. The pool sends out the 4.98 trillion, and the token burns 4% of that **in addition**: 199.18 billion WDOGE.
   This is the whole reserve except for **1 wei** ([output.txt:252](output.txt)).
4. They call `sync()`, and the pool records its new reserve: 1 wei of WDOGE against 2,978.66 WBNB ([output.txt:367](output.txt)).
5. WDOGE is now extremely expensive. The attacker sells their other WDOGE and gets all of the WBNB. They repay 2,908 WBNB and
   keep **70.66 WBNB** ([output.txt:499](output.txt)).

---

## Root cause

```solidity
uint256 onePercent = findOnePercent(amount);
uint256 tokensToBurn = onePercent *4;
...
uint256 tokensToTransfer = amount - tokensToBurn - tokensToRedistribute - toFeeWallet-todev;   // 90%

_balances[sender].amount -= amount;       // the sender pays 100%, and this includes the 4% for the burn
_balances[recipient].amount += tokensToTransfer;
...
_burn(sender, tokensToBurn);              // ⚠️ the sender pays the 4% again
```
([WDOGE.sol:224-249](sources/WDOGE_46bA8a/WDOGE.sol#L224-L249))

For a normal user, this is a slightly higher fee. For a pool, it is dangerous. A pool stores its reserves as numbers, and
`skim()` relies on simple arithmetic: *balance − reserve = surplus; if I send the surplus, the reserve is left.*

```solidity
function skim(address to) external lock {
    _safeTransfer(_token0, to, IERC20(_token0).balanceOf(address(this)).sub(reserve0));
```
([PancakePair.sol:483-488](sources/PancakePair_B3e708/PancakePair.sol#L483-L488))

With WDOGE, sending the surplus also costs 4% of the surplus. The attacker can choose how large the surplus is, so they
also choose how much of the reserve is burned:

| | WDOGE |
|---|---:|
| Pool's balance before `skim()` ([output.txt:250](output.txt)) | 5,178,624,112,169.63 |
| Reserve | 199,177,850,468.06 |
| Surplus, sent to the attacker | 4,979,446,261,701.57 |
| 4% burn on top, paid from the reserve ([output.txt:252](output.txt)) | 199,177,850,468.06 |
| **Left in the pool** ([output.txt:364](output.txt)) | **1 wei** |

The attacker chose the amount so that 4% of the surplus is exactly the reserve minus 1 wei.

`skim()` and `sync()` themselves work as designed. They are safe with a token whose sender pays exactly the amount that was asked for.

---

## Preconditions

- A pool holds the token and pays the token's fees like every other holder. WDOGE had no exception for it.
- Enough WDOGE to make the surplus about 25 times larger than the pool's reserve. The attacker first buys most of the pool's WDOGE, so the
  remaining reserve is small.
- WBNB for this purchase. The attacker borrows it from the WBNB/USDT pool and returns it in the same transaction.

### The steps in numbers

| # | Step | WDOGE reserve | WBNB reserve | Trace |
|---|---|---:|---:|---|
| 1 | Buy with 2,900 WBNB | 199,177,850,468 | 2,978.66 | [:114-227](output.txt) |
| 2 | Send 5,532,718,068,557 WDOGE to the pool | same | same | [:234-236](output.txt) |
| 3 | `skim()` | same, but the balance is 1 wei | same | [:248-253](output.txt) |
| 4 | `sync()` | **1 wei** | 2,978.66 | [:362-367](output.txt) |
| 5 | Send 4,466,647,961,092 WDOGE and take 2,978.66 WBNB | 4,109,316,124,204 | 0.00000000000001 | [:371-487](output.txt) |
| 6 | Repay 2,908 WBNB | | | [:492](output.txt) |

---

## Diagrams

```mermaid
flowchart TD
    FL["Borrow 2,900 WBNB and buy WDOGE<br/>pool: 199.18 billion WDOGE, 2,978.66 WBNB"] --> T1["Send 5.53 trillion WDOGE to the pool<br/>surplus after fees: 4.98 trillion"]
    T1 --> SK["skim(): the pool sends the surplus"]
    SK --> BU["The token burns 4% on top, from the pool:<br/>199.18 billion = the whole reserve"]
    BU --> SY["sync(): WDOGE reserve = 1 wei"]
    SY --> SW["Sell WDOGE for all 2,978.66 WBNB"]
    SW --> RP["Repay 2,908 WBNB, keep 70.66"]

    style BU fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style SY fill:#fff3e0,stroke:#ef6c00
    style RP fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Take every fee out of the amount.** The sender's balance must fall by exactly `amount`. This is the fix below.
2. **Test this rule:** for every transfer, *what the sender loses = the amount*. Also test it with a pool as the sender, for example
   with `skim()`.
3. **Or leave pools out of fees and burns.** CertiK recommends this. It works, but someone has to keep the list of pools up to date.
4. **Never burn from a pool as a side effect.** A pool with fewer tokens and the same WBNB has a higher token price, and
   anyone can sell at this price.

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
or new state. The pair stays an ordinary fee-on-transfer holder.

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

*Reference: CertiK, [Wiener DOGE exploit](https://www.certik.com/blog/wiener-doge-exploit), Apr 25, 2022.*
