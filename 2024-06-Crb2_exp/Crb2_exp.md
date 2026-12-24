# CRB2 Exploit — Dividends for Tokens That Were Bought a Moment Before

> **Vulnerability classes:** vuln/defi/reward-accounting · vuln/logic/reward-calculation · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted into a standalone project).
> Passing run: [output.txt](output.txt).
> Verified vulnerable source: [sources/ATOKEN_ee6De8/ATOKEN.sol](sources/ATOKEN_ee6De8/ATOKEN.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **≈ 15,125.83 USDT** (~$15.1K) extracted to the attacker EOA |
| **Vulnerable contract** | `CRB2` (ATOKEN) — [`0xee6De822159765daf0Fd72d71529d7ab026ec2f2`](https://bscscan.com/address/0xee6De822159765daf0Fd72d71529d7ab026ec2f2#code) |
| **Victim pool** | CRB2/USDT PancakePair — [`0x03b051dF794b36E1767cD083fFfDEbbF573eCDA6`](https://bscscan.com/address/0x03b051dF794b36E1767cD083fFfDEbbF573eCDA6) |
| **Flash-loan source** | PancakeV3 USDT/WBTC pool — [`0x46Cf1cF8c69595804ba91dFdd8d6b960c9B0a7C4`](https://bscscan.com/address/0x46Cf1cF8c69595804ba91dFdd8d6b960c9B0a7C4) (0.05% fee) |
| **Attacker EOA** | [`0x65bBA34C11aDd305cB2A1f8A68ceCbd6E75089Cd`](https://bscscan.com/address/0x65bba34c11add305cb2a1f8a68cecbd6e75089cd) |
| **Attacker contract** | [`0x73ceea4C6571DbCf9BCc9eA77b1D8107b1D46280`](https://bscscan.com/address/0x73ceea4C6571DbCf9BCc9eA77b1D8107b1D46280) |
| **Attack tx** | [`0xde59f5bd65e8f48e5b6137a3b4251afbb9b6240d1036fa6f030e21ab6d950aac`](https://bscscan.com/tx/0xde59f5bd65e8f48e5b6137a3b4251afbb9b6240d1036fa6f030e21ab6d950aac) |
| **Chain / block / date** | BSC / 39,651,175 / 2024-06-16 |
| **Compiler** | Solidity v0.8.18, optimizer **1 run** |
| **Bug class** | Dividends are paid for the current balance, without asking how long the holder has had the tokens |

---

## TL;DR

CRB2 pays dividends in USDT to its holders. It only looks at the balance **at this moment**. Somebody who bought a second ago gets
the same as somebody who has held for a year. And anyone can start a payment as often as they like. So the attacker first filled the pot
for dividends, then bought tokens, and then started the payments again and again.

1. The attacker borrows 50,000 USDT with a flash loan.
2. They buy and sell CRB2 70 times. At each sale, the token contract also sells CRB2 from its reserve, and most of the USDT goes into
   the **pot for dividends**: 36,988.50 USDT in all.
3. They buy CRB2 for 6,635.86 USDT with their own wallet. This wallet is already in the list of holders.
4. They send tiny amounts of CRB2 to the token contract, 3,350 times. Each time the contract may pay dividends. In all,
   **41,075.97 USDT** are paid out, and a large part goes to the attacker's wallet.
5. They repay the loan and keep **15,125.83 USDT**. The money comes from the trading pool.

> The saved trace of this attack has only the balances before and after it ([output.txt:6-7](output.txt)). The amounts for the
> dividends come from our test of the original contract, which ends with 15,099.29 USDT because its setup is a little
> different. See the Fix section.

---

## Background — what CRB2 does

CRB2 is a token on BSC with many extra rules: a fee of 5% for each trade, rewards for inviting friends, and two kinds of dividends in
USDT, one for holders of the token and one for liquidity providers.

- A reserve of CRB2 lies at an address called `maxHodler`.
- When somebody sells, the contract also sells some CRB2 of this reserve to the pool. **65%** of the received USDT go into the
  pot for holders ([ATOKEN.sol:1239-1255](sources/ATOKEN_ee6De8/ATOKEN.sol#L1239-L1255)).
- From time to time, the contract pays a part of the pot to the next ten holders in its list.

---

## The vulnerable code

```solidity
user = HolderUser[startNftIndex];
haveTokenAmount = super.balanceOf(user);                          // ⚠️ the balance at this moment
if(haveTokenAmount >= 10**18){
    rewardAmount = haveTokenAmount.mul(thisAmount).div(tokenTotal);
    USDT.transfer(user, rewardAmount);
```
([ATOKEN.sol:1359-1364](sources/ATOKEN_ee6De8/ATOKEN.sol#L1359-L1364))

The developers had an idea against this. They wanted to remember when a holder received tokens and to wait for 60 seconds.
But these lines are switched off:

```solidity
//mapping (address => uint256) private _recipientTime;
...
//require(_recipientTime[user].add(60) <= block.timestamp, "time");
```
([ATOKEN.sol:951](sources/ATOKEN_ee6De8/ATOKEN.sol#L951), [ATOKEN.sol:984](sources/ATOKEN_ee6De8/ATOKEN.sol#L984))

---

## Root cause — why it was possible

**A reward for holding was paid to somebody who didn't hold.** Three things come together:

| Fact | What the attacker does with it |
|---|---|
| Dividends depend only on the balance now | buys tokens just before the payment |
| Sales by anyone fill the pot with the pool's USDT | trades 70 times and fills the pot |
| Anyone can start payments with tiny transfers | starts thousands of them in one transaction |

The first point is the real mistake. If only older balances count, the other two bring the attacker nothing.

### What is not the cause

- **`sellToken()`.** An older version of this page said that the contract sells all its collected fees and gives 95% of the USDT
  to the caller. This isn't correct. The contract sells its collected tokens for another address (`_marketAddress`). The
  caller gets 95% only for their own tiny amount.
- **The fee of 5%.** It makes the 70 trades expensive for the attacker. It isn't the source of the profit.
- **The flash loan.** It only gives the money for the trades.

---

## Preconditions

- The attacker's wallet is already in the list of holders.
- The reserve `maxHodler` has CRB2, and the pool has USDT.
- Payments can be started many times in one transaction.
- 50,000 USDT, from a PancakeSwap V3 flash loan. The fee is 25 USDT.
- A lot of gas: about 525 million.

---

## Attack walkthrough (with on-chain numbers)

All steps are in `pancakeV3FlashCallback` ([test/Crb2_exp.sol:58-99](test/Crb2_exp.sol#L58-L99)).

| # | Step | Effect |
|---|---|---|
| 1 | Flash loan of 50,000 USDT | money for the trades |
| 2 | **70 × buy CRB2 with 1/10 of the pool's USDT and sell them again** | 36,988.50 USDT go into the pot. 4,146.21 were already there |
| 3 | Send 2,000 USDT to the token contract | it can pay out at once |
| 4 | **Buy CRB2 for 6,635.86 USDT, receiver = the attacker's wallet** | the wallet has a large balance now |
| 5 | **100 + 250 tiny transfers to the token contract** | payments to ten holders at a time, also to the wallet |
| 6 | Take half of the CRB2 from the wallet and sell them; take the USDT from the wallet | part of the money is back |
| 7 | **3,000 more tiny transfers** | more payments |
| 8 | Repay 50,025 USDT | — |
| 9 | Send the rest to the wallet | **15,125.83 USDT** |

### Profit accounting (USDT)

| Item | Amount |
|---|---:|
| Attacker's wallet before ([output.txt:6](output.txt)) | 0.00 |
| Attacker's wallet after ([output.txt:7](output.txt)) | **15,125.83** |
| Pool before | 48,246.81 |
| Pool after (our test) | 2,662.68 |

The pool lost much more than the attacker won. The rest went to other holders, to fees and to the project's wallets.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as CRB2/USDT pool
    participant T as CRB2 contract
    participant W as Attacker's wallet

    loop 70 times
        A->>P: buy CRB2, then sell CRB2
        T->>P: also sell CRB2 from the reserve
        P-->>T: USDT for the dividend pot
    end
    A->>P: buy CRB2 for 6,636 USDT
    P-->>W: CRB2, a large balance
    loop 3,350 times
        A->>T: tiny transfer
        rect rgb(255,235,238)
        T->>W: dividend for the balance right now
        end
    end
    A->>A: repay 50,025 USDT, keep 15,126
```

### Who should get a dividend?

```mermaid
flowchart TD
    D["Dividend payment"] --> Q{"How long has this holder<br/>had the tokens?"}
    Q -. "CRB2 doesn't ask" .-> B["Paid in full,<br/>even after one second"]
    Q -- "less than 60 seconds" --> S["Skipped (fixed)"]
    Q -- "longer" --> G["Paid"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S fill:#c8e6c9,stroke:#2e7d32
    style G fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **70 rounds with 1/10 of the pool**: each round costs fees, but it moves USDT from the pool into the pot.
- **6,635.86 USDT**: the attacker had tested which purchase brings the most.
- **1/10,000 of the balance**: the tiny amount for one transfer.
- **100, 250 and 3,000 transfers**: the contract pays only a small part of the pot at a time, and only to ten holders. So many
  calls are needed.

---

## Remediation

1. **Pay only for tokens that a holder has had for some time.** See the Fix section.
2. **Better: count the time.** A holder should get a dividend for each day with the tokens. This also stops attackers who use their
   own money and wait for a minute.
3. **Limit the payments**, for example to one round in each block.
4. **Don't let a stranger's sale trigger another sale by the contract.** This is how the pool's USDT got into the pot.
5. **Don't switch off protections before the launch.** The code for this one was already written.

---

## Fix

**Pay holder dividends only on balances held for at least 60 seconds.** CRB2 records
`_recipientTime[to] = block.timestamp` whenever an address receives CRB2 (in `_transfer` and in the
BNB buy path `_buyToken`), and the holder-dividend loop in `_splitOtherToken2HolderUser` skips a
holder whose balance arrived less than 60 seconds ago. The `_recipientTime` mapping (commented out
in the deployed source) is declared after every existing state variable, so the storage layout is
unchanged; no function signature changes.

```diff
             super._transfer(address(pool), user, _poolHaveAmount.div(98).mul(95));
         }
-        //_recipientTime[user] = block.timestamp;
+        _recipientTime[user] = block.timestamp; // FIX: record when the buyer received CRB2
     }
 ...
 		require(to != from, "ERC20: transfer to the same address");
 		require(amount>0);
-
+        _recipientTime[to] = block.timestamp; // FIX: record when `to` last received CRB2
         bool isInviter = from != uniswapV2Pair && balanceOf(to) == 0 && perparInviter[to] == address(0) && amount >= 10**15;
 ...
                     user = HolderUser[startNftIndex];
                     haveTokenAmount = super.balanceOf(user);
-                    if(haveTokenAmount >= 10**18){
+                    if(haveTokenAmount >= 10**18 && _recipientTime[user].add(60) <= block.timestamp){ // FIX: no dividend on a balance received < 60s ago
                         rewardAmount = haveTokenAmount.mul(thisAmount).div(tokenTotal);
 ...
                     user = HolderUser[i];
                     haveTokenAmount = super.balanceOf(user);
-                    if(haveTokenAmount >= 10**18){
+                    if(haveTokenAmount >= 10**18 && _recipientTime[user].add(60) <= block.timestamp){ // FIX: no dividend on a balance received < 60s ago
                         rewardAmount = haveTokenAmount.mul(thisAmount).div(tokenTotal);
 ...
+
+    // FIX: appended after every existing state variable, so the storage layout is unchanged.
+    mapping (address => uint256) private _recipientTime;
 }
```

**Why it stops the exploit.** The profit does not come from `sellToken` paying the caller for the
contract's fee balance: `_swapAndLiquify` sells that balance to `_marketAddress`, and the caller
only gets 95% of the USDT from its own dust. It comes from the holder dividends. The 70 wash sells
make `_checkHodlerSell` sell CRB2 from the `maxHodler` reserve into the pair and book 65% of the
USDT as holder dividends: 36,988.50 USDT is booked during the attack on top of the 4,146.21 USDT
already unpaid, and 41,075.97 USDT of dividends is paid out. The attacker then spends 6,635.86 USDT
buying CRB2 onto its EOA, a holder already in `HolderUser`, and the dust `transfer(CRB2, x)` calls
run dividend rounds that pay that EOA pro rata to its spot balance. With the fix the EOA's balance
arrived in the same block, so every round in the transaction skips it. Without those dividends the
attack contract cannot repay the 50,025 USDT flash loan, and the whole transaction reverts with
`BEP20: transfer amount exceeds balance`; the EOA gets 0 USDT and the pair keeps its 48,246.81 USDT.

**Provenance.** No post-mortem, fix commit or fixed redeploy of CRB2 was found (the
[DeFiHackLabs entry](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/past/2024/README.md#20240616-crb2---business-logic-flaw)
has no analysis links), so this fix is ours. It re-enables the holding timer the developers left
commented out (`_recipientTime`, with the 60-second window of the commented-out check in
`sellToken`) and applies it to dividend eligibility, the step that pays the attacker. Limits: it
stops only same-transaction (flash-loan) dividend capture. An attacker who funds the position with
its own capital, waits 60 seconds and then triggers dividend rounds is still paid pro rata to its
balance; a time-weighted dividend tracker would stop that, but it is a rewrite, not a minimal patch.
Every receipt of CRB2 restarts a holder's 60-second window, and `_transfer` only requires
`amount > 0`, so anyone can send a holder 1 wei of CRB2 just before a round to make that round skip
it; the skipped share stays in the pot for later rounds.

**Verified with Foundry.** The patched source ([patch/src/ATOKEN.sol](patch/src/ATOKEN.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live CRB2 at the
fork block ([patch/runtime/](patch/runtime/0xee6de822159765daf0fd72d71529d7ab026ec2f2.hex)).
[test/Crb2_patch.sol](test/Crb2_patch.sol) runs the same attack against both versions. The attack
uses 525M to 613M gas, more than the fork block's gas limit, so the suite (including the original
`testExploit`) needs the gas flags:

```bash
_shared/run_poc.sh 2024-06-Crb2_exp --disable-block-gas-limit --gas-limit 2000000000 -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_dividendDrain` (control, original code) | PASS: attacker EOA ends with 15,099.29 USDT; 4,146.21 USDT of dividends unpaid before the attack, 36,988.50 USDT booked and 41,075.97 USDT paid out during it; pair USDT 48,246.81 → 2,662.68 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BEP20: transfer amount exceeds balance`; EOA 0 USDT, pair keeps 48,246.81 USDT and its CRB2, CRB2's USDT unchanged |
| `test_patched_dividendsPaidAfterHoldingPeriod` (dividends still work) | PASS: a holder who just bought is skipped in that block, then paid 0.0215 USDT by a round 61 s later |

**No in-browser replay.** This page has no EVM Playground, so there is no Patched mode to try here; the Foundry test above is what verifies the fix.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under `forge test`'s whole-project build):

```bash
_shared/run_poc.sh 2024-06-Crb2_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 39,651,175). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block. The
  pre-configured `https://bnb.api.onfinality.io/public` rate-limits (HTTP 429) under the heavy
  per-iteration storage reads, so it was swapped for blastapi.
- **Runtime note:** the PoC executes thousands of swap/transfer loop iterations against forked
  state. A full `-vvvvv` trace builds an enormous in-memory trace tree (multi-GB) and is slow; the
  recorded passing run used `-vv` (~13 min, ~120 MB RAM). The result is identical — `[output.txt](output.txt)`
  shows `[PASS]`.

Expected tail:

```
Ran 1 test for test/Crb2_exp.sol:crb2
[PASS] testExploit() (gas: 525227274)
Logs:
  busd: 0.000000000000000000
  busd: 15125.833816492762712757

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 799.18s
```

---

*Reference: DeFiHackLabs — CRB2, BSC, ~$15K. Vulnerable contract source:
[sources/ATOKEN_ee6De8/ATOKEN.sol](sources/ATOKEN_ee6De8/ATOKEN.sol).*
