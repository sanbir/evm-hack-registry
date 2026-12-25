# ATR — an LP dividend is claimed again from every fresh address the LP is moved to

> On 14 December 2026 the ATR/USDT PancakeSwap pair on BNB Chain paid the same LP dividend over and over, once from each of 85 throwaway addresses the attacker shuttled one liquidity position through, minting unbacked ATR it then sold for the pair's USDT.
>
> **Vulnerability classes:** vuln/defi/dividend-double-claim · vuln/logic/per-address-claim-accounting · vuln/defi/unbacked-mint

---

## Key info

| | |
|---|---|
| **Loss** | Reproduction keeps **2939.827032227950434639 USDT** (2475.85 in the first transaction, 463.98 in the second); the pair's USDT reserve falls from 3995.38 to 1046.74. Headline on-chain loss ~**3.37K USDT** (3,378.44 USDT out of the pair, 3,369.54 USDT to the attacker across the two transactions) |
| **Chain / block / date** | BNB Chain (chainId 56) / fork block **139,373,051** (one block before the first attack tx) / 2026-12-14 |
| **Vulnerable token** | ATR [`0x8F5505762ec93e8F2D86BeF8ecdD8fdFe456ac25`](https://bscscan.com/address/0x8f5505762ec93e8f2d86bef8ecdd8fdfe456ac25#code) (verified) |
| **Victim** | ATR/USDT pair [`0x9698556cE748863659aAA7de16f678EDEA73eDdd`](https://bscscan.com/address/0x9698556ce748863659aaa7de16f678edea73eddd) and its other LP holders |
| **Example tx** | [`0x3be10740…f97a7`](https://bscscan.com/tx/0x3be10740c2705970c8a7149ed11a58cea6ff8f50eba45237e16ae04bb6df97a7) and [`0x98110060…cb90e`](https://bscscan.com/tx/0x98110060c08770deb85161f87c36ce68b2229ba8b47306379de01f88787cb90e) |

## TL;DR

ATR skims 2% of every pair trade into `feihongpool` and distributes it to liquidity providers. `feihong()`, called on every transfer, closes a dividend round once `feihongpool >= _maxfeihong`: it pushes `feihongpool / pair.totalSupply()` into the `feihongdetail` array, then credits the transfer's sender with `feihongdetail[last] * pair.balanceOf(sender)` whenever `userfeihong[sender]` is behind the last round.

Three things are wrong at once. The claim is recorded **per address** (`userfeihong[sender]`), the LP balance is read **at claim time** (`pair.balanceOf(sender)`), and the credit is **minted straight into `_balances` with nothing debited to back it**. So the very same LP token, moved to a fresh address that is behind the last round, is paid the dividend again — from each address it visits.

The attacker buys ATR (its own 2% fee closes a round at the small, pre-existing LP supply), adds liquidity to get an LP position, then passes that one position through 85 throwaway helper contracts. Each helper makes a zero-amount ATR transfer, is credited `feihongdetail[last] * lp` ATR out of thin air, and forwards the ATR and the LP to the next. The attacker sells all the unbacked ATR into the pair, removes its liquidity, sells the rest, and repays a PancakeSwap V3 USDT flash loan. The pair's other LP holders are left short the USDT. No price or reserve is manipulated — a dividend is simply claimed many times and the unbacked tokens are sold.

## The call

```solidity
// ATR.feihong(), called on every transfer. The sender's LP balance is read now,
// the claim pointer is per-address, and the credit is minted with nothing backing it.
if (userfeihong[fromad] < feihongdetail.length - 1) {
    for (uint256 i = userfeihong[fromad] + 1; i < feihongdetail.length; i++) {
        tmp = feihongdetail[i] * ilpvalue;             // ilpvalue = pair.balanceOf(fromad), read at claim time
    }
    _balances[fromad] = _balances[fromad].add(tmp);    // @> unbacked mint, re-claimable from every fresh address
    userfeihong[fromad] = feihongdetail.length - 1;
}
```

Each throwaway helper triggers it with a single `atr.transfer(address(this), 0)` while holding the LP, then forwards everything on.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as PancakeV3 flash
    participant P as ATR USDT pair
    participant T as ATR token
    participant H as 85 helpers
    A->>F: flash borrow USDT
    A->>P: buy ATR
    Note over T: 2 percent fee closes a dividend round
    A->>P: add liquidity and mint LP
    loop each helper
        A->>H: send the same LP
        H->>T: zero amount transfer
        Note over T: credits feihongdetail times LP unbacked
        H->>A: return ATR and LP
    end
    A->>P: sell the unbacked ATR
    A->>P: remove liquidity and sell the rest
    A->>F: repay the loan and keep the USDT
```

## Fix

**Back every dividend with the fees that funded it, and never pay out more than that.** The protocol intends each closed round to distribute exactly the `feihongpool` it accumulated from the 2% fees. Today nothing enforces that: `feihongpool` is zeroed at round close and the per-LP figure in `feihongdetail` is then multiplied by whatever LP balance a caller presents, as many times as it is presented. Track the fees still owed in a backing accumulator and debit each payout from it; once a round's fees are exhausted, further claims pay zero. The invariant restored is **total dividends paid for a round ≤ fees collected for that round**, which no number of fresh addresses or late-minted LP can break.

```diff
     uint256 internal feihongpool;
+    uint256 internal feihongbacking;   // fees already collected and still owed to LPs
     uint256[] internal feihongdetail;
     mapping(address=>uint256) internal userfeihong;
@@ function  feihong(address fromad,uint256 ilpvalue) internal{
            if(feihongpool>=_maxfeihong ){
                uint256 tmp=feihongpool.div(ERC20(pooladdress).totalSupply());
+                feihongbacking=feihongbacking.add(feihongpool);   // the round is backed by the fees it holds
                feihongpool=0;
                feihongdetail.push(tmp);
            }

            uint256 tmp;
            if(userfeihong[fromad]<feihongdetail.length-1){
                for(uint256 i=userfeihong[fromad]+1;i<feihongdetail.length;i++){
                    tmp=feihongdetail[i]*ilpvalue;
                }
+                if(tmp>feihongbacking) tmp=feihongbacking;        // never pay more than the fees collected
+                feihongbacking=feihongbacking.sub(tmp);
                _balances[fromad]=_balances[fromad].add(tmp);
                userfeihong[fromad]=feihongdetail.length-1;
            }
     }
```

**Why it stops the exploit.** The first helper's claim is capped at `feihongbacking` — the actual 2% fees the round collected — and debits it to (near) zero. The remaining 84 helpers then receive 0, because the backing is gone. The attacker extracts the round's real fees at most once, a tiny amount next to the 44,500 USDT flash loan and the slippage of a four-times-reserve round trip, so the whole sequence can no longer repay the flash at a profit. Legitimate LPs are unaffected: they still receive their share of the fees, which is all the backing can ever release.

**Provenance and why there is no etched patch here.** The ATR source is verified on BscScan (solc 0.6.12, optimizer disabled). The fix above is ours, written to the analysis; no fixed redeploy by the project was found. It is not shipped as an etched-runtime patch in this folder because the correct fix adds a state variable (`feihongbacking`), which changes the contract's storage layout — it cannot be etched over the live contract's settled storage without shifting `feihongdetail`, `userfeihong` and `isinclude` onto corrupted slots. A storage-preserving one-line alternative (gating the payout on the existing `isinclude` flag, which fresh pass-through addresses never have) does block this exploit, but it also denies dividends to legitimate LPs who have not yet sold ATR to the pair, so it trades the bug for a feature regression. The diff above is the recommended fix; the mechanical reproduction and negative control below stand on their own.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ATR_exp -vv
```

`testExploit` runs the sequence twice, as the two on-chain transactions did, and asserts both are profitable (first 2475.85 USDT, second 463.98 USDT; the pair's USDT falls from 3995.38 to 1046.74). `testControlNoReclaimLoopNoProfit` runs the identical buy / add-liquidity / sell / remove round trip **without** the fresh-address re-claim loop — the one step that makes the attack pay — and asserts it ends in a loss (−1368.14 USDT), isolating the dividend double-claim as the source of the profit.
