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

**Pay the LP dividend out of the fees collected for it instead of minting it.** When a dividend round closes, its fees (`feihongpool`) are credited to the token's own balance, `_balances[address(this)]`, which becomes the dividend escrow. A claim is capped at what the escrow holds and is debited from it. The change is three added lines in `feihong()`. It adds no state variable and changes no function signature, so the storage layout and the interface stay as they are.

```diff
     function  feihong(address fromad,uint256 ilpvalue) internal{
            if(feihongpool>=_maxfeihong ){
                 uint256 tmp=feihongpool.div(ERC20(pooladdress).totalSupply());
+                _balances[address(this)]=_balances[address(this)].add(feihongpool); // escrow the round's fees: they back its dividend
                 feihongpool=0;
                 feihongdetail.push(tmp);
            }

            uint256 tmp;
            if(userfeihong[fromad]<feihongdetail.length-1){
                for(uint256 i=userfeihong[fromad]+1;i<feihongdetail.length;i++){
                    tmp=feihongdetail[i]*ilpvalue;
                }
+               if(tmp>_balances[address(this)]) tmp=_balances[address(this)]; // never pay more than the fees held in escrow
+               _balances[address(this)]=_balances[address(this)].sub(tmp); // the dividend is transferred from the escrow, not minted
                _balances[fromad]=_balances[fromad].add(tmp);
                userfeihong[fromad]=feihongdetail.length-1;
            }
     }
```

**Why it stops the exploit.** The attack needs every fresh address to be paid `feihongdetail[last] * lp` again. In the first round that is 1,317,960.11 ATR per address and 112,026,609.72 ATR over the 85 addresses, while the round had collected 1,055,334.18 ATR of fees. With the fix the round's fees go into the escrow (1,055,339.73 ATR with the 5.55 ATR the token contract already held). The first address asks for 1,317,960.11 ATR and is paid the 1,055,339.73 ATR in the escrow. The other 84 addresses are paid 0. The round then ends about 1,242.57 USDT down, the flash-loan repayment reverts with `BEP20: transfer amount exceeds balance`, and the attacker gets nothing. The pair keeps its 3,995.38 USDT.

An honest LP is paid as before. In the test an LP holding 1.98% of the pair is paid 16,488.43 ATR when a round with 1,088,287.01 ATR of fees closes. That is `feihongdetail[last] * lp`, the amount the original code pays; it is below 1.98% of the fees because the original `feihongpool / totalSupply` division rounds the per-LP figure down, which the fix leaves alone.

**Provenance.** The fix is ours. No post-mortem or fixed redeploy by the project was found. It removes the unbacked mint. It does not change who is paid: the LP balance is still read when the claim is made, so the first address to claim after a round closes can take up to the whole round, and LP added after the close is still counted. What an attacker can take is now limited to the fees collected, not the pair's reserves. Splitting each round fairly needs LP staking or balance snapshots, which is a redesign of the dividend and not a patch.

Two notes on the state the patched code runs on. The escrow slot, `_balances` of the token's own address, holds 5.55 ATR at the fork block (ATR that was once sent to the token contract); the Playground overlay and the test set that value, because the offline fork state only holds the slots the original run read. And rounds that closed before the patch have no escrow, because their fees were zeroed without being set aside, so a late claim for one of them is paid only from what the escrow holds. A real deployment of this fix would fund the escrow for them.

**Verified with Foundry.** The patched source ([patch/src/ATR.sol](patch/src/ATR.sol)) is compiled with the on-chain token's settings (solc 0.6.12, optimizer off; the original source reproduces the deployed bytecode) and etched over the token at the fork block ([patch/runtime/](patch/runtime/0x8f5505762ec93e8f2d86bef8ecdd8fdfe456ac25.hex)). [test/ATR_patch.sol](test/ATR_patch.sol) runs the Playground exploit ([test/2026-12-ATR.sol](test/2026-12-ATR.sol)) against both versions. From this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ATR_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: the attacker gains 2939.827032227950434639 USDT; the pair's USDT falls from 3995.38 to 1046.74 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; the attacker gains 0; the pair's USDT and ATR balances are unchanged |
| `test_patched_reclaimLoopIsPaidTheFeesOnce` (one attack round with own USDT, patched code) | PASS: the first address is paid 1,055,339.73 ATR, exactly the escrow; the other 84 are paid 0; the round ends 1,242.57 USDT down |
| `test_patched_honestLpIsPaidItsDividend` (functionality) | PASS: an LP with 1.98% of the pair is paid 16,488.43 ATR = `feihongdetail[last] * lp`, taken from the escrow |

The control runs `Exploit.run()` with gas metering paused: forge halts a call that spends more than the fork block's gas limit of 80,000,000, and the two attack rounds in one call spend more than that. The Playground gives the call 3,000,000,000 gas.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the cap in `feihong()` at the first fresh address's claim, where 1,317,960.11 ATR is cut to the 1,055,339.73 ATR in the escrow.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-ATR_exp -vv
```

`testExploit` runs the sequence twice, as the two on-chain transactions did, and asserts both are profitable (first 2475.85 USDT, second 463.98 USDT; the pair's USDT falls from 3995.38 to 1046.74). `testControlNoReclaimLoopNoProfit` runs the identical buy / add-liquidity / sell / remove round trip **without** the fresh-address re-claim loop — the one step that makes the attack pay — and asserts it ends in a loss (−1368.14 USDT), isolating the dividend double-claim as the source of the profit.
