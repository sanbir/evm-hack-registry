# bEarn / bVaults BUSD-Alpaca Exploit — The Strategy Mixes Up BUSD and ibBUSD and Counts the Difference Twice

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/wrong-unit · vuln/defi/share-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated PoCs that do not
> whole-compile, so this one was extracted). Full verbose trace: [output.txt](output.txt).
> Verified source of the bank: [BvaultsBank.sol](sources/BvaultsBank_406cfa/BvaultsBank.sol).

---

## Key info

| | |
|---|---|
| **Loss (this PoC)** | **123,089.10 BUSD (~$123K)** extracted from the bVaults BUSD-Alpaca strategy in a single transaction (the broader bVaults/Alpaca incident totalled ~$11M). |
| **Vulnerable contract** | `BvaultsBank` (behind proxy) — [`0xB390B07fcF76678089cb12d8E615d5Fe494b01Fb`](https://bscscan.com/address/0xb390b07fcf76678089cb12d8e615d5fe494b01fb#code) (impl `0x406cfaae2c8e30a70b90baa52e753b6c17c1df9c`) |
| **Victim pool / strategy** | bVaults pool **pid 13**; BUSD-Alpaca strategy `0x21125d94Cfe886e7179c8D2fE8c1EA8D57C73E0e`, which deposits into Alpaca `ibBUSD` vault `0x7C9e73d4C71dae564d41F78d56439bB4ba87592f` |
| **Flash-loan source** | Cream `CErc20Delegator` (BUSD) — `0x2Bc4eb013DDee29D37920938B96d353171289B7C` (impl `0xb316F4F692d3bc53B79C83c97fDD45bC94255F53`) |
| **Want token** | BUSD — `0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56` |
| **Attacker EOA** | `0x47f341d896b08daacb344d9021f955247e50d089` |
| **Attacker contract** | `0xef39f14213714001456e2e89eddbdf8c850c3be6` |
| **Attack tx** | `0x603b2bbe2a7d0877b22531735ff686a7caad866f6c0435c37b7b49e4bfd9a36c` |
| **Chain / fork block / date** | BSC / 7,457,124 / ~May 2021 |
| **Compiler** | `BvaultsBank` Solidity v0.6.12, optimizer (999999 runs); proxy/strategy similar era |
| **Bug class** | Wrong unit: `BvaultsStrategy.withdraw()` passes an amount of BUSD to functions that expect an amount of ibBUSD shares |

---

## TL;DR

bVaults puts users' BUSD into Alpaca. Alpaca gives back ibBUSD, a share token that was worth **1.027 BUSD** at the time.
When a user wants 1,000 BUSD back, the strategy should redeem about 974 ibBUSD. Instead it redeemed 1,000 ibBUSD. It
received too much BUSD, paid the user the correct amount and kept the rest. At the next deposit the strategy found this
extra BUSD in its own account and counted it as **new money**. So its books grew each time, although nobody had added
anything. The attacker repeated this ten times with a flash loan and took their part of the invented growth.

1. The attacker borrows all BUSD that Cream has: 7,804,239 BUSD ([output.txt:37](output.txt)).
2. They deposit it into pool 13. The strategy gives it to Alpaca and gets 7,598,067 ibBUSD
   ([output.txt:90](output.txt), [output.txt:111](output.txt)).
3. They call `emergencyWithdraw()`. The strategy should redeem those 7,598,067 ibBUSD. It redeems **7,804,239 ibBUSD**
   ([output.txt:241](output.txt)) and gets **8,016,006 BUSD** ([output.txt:247](output.txt)). The attacker receives
   their 7,804,239 BUSD. **211,767 BUSD stay in the strategy.**
4. They deposit again. The strategy sends its whole balance to Alpaca, 8,016,006 BUSD ([output.txt:322](output.txt)), and
   adds all of it to `wantLockedTotal`. The books are now 211,767 BUSD too high.
5. The attacker owns about 6.5% of the shares, so their next withdrawal is 13,838 BUSD larger. After ten rounds they repay
   the loan and keep **123,089.10 BUSD** ([output.txt:5-7](output.txt)).

---

## Background — what bVaults / bEarn is

bVaults is a yield aggregator on BSC. It has two parts:

- **`BvaultsBank`** talks to the users. For each user it stores a number of **shares**. A share is worth
  `wantLockedTotal / sharesTotal` BUSD.
- **`BvaultsStrategy`** works with the money. For pool 13 it deposits BUSD in Alpaca and stakes the ibBUSD in Alpaca's
  FairLaunch contract. It keeps the two numbers `wantLockedTotal` (all BUSD of the users) and `sharesTotal`.

ibBUSD is a normal interest-bearing token. Its value rises slowly because borrowers pay interest. In the trace,
7,804,239 BUSD buy 7,598,067 ibBUSD, so one ibBUSD is worth 1.0271 BUSD. Nobody manipulated this price.

| Value in the trace | |
|---|---|
| BUSD in Cream | 7,804,239.11 |
| `wantLockedTotal` after the first deposit | 119,429,198.39 BUSD ([output.txt:206](output.txt)) |
| `sharesTotal` | 102,662,104.46 ([output.txt:208](output.txt)) |
| Shares of the attacker | 6,708,573.96 (6.5%) |
| Flash loan fee | 2,341.27 BUSD |

---

## The vulnerable code

### 1. The strategy redeems the wrong amount

```solidity
function withdraw(address, uint256 _wantAmt) public onlyOwner nonReentrant returns (uint256) {
    ...
    if (isAutoComp && !strategyStopped) {
        IFairLaunch(farmContractAddress).withdraw(address(this), pid, _wantAmt); // ⚠️ expects ibBUSD, gets a BUSD amount
        IVault(vaultContractAddress).withdraw(_wantAmt);                         // ⚠️ the same mistake
    }
    ...
    wantLockedTotal = wantLockedTotal.sub(_wantAmt);        // only the user's part is subtracted
    IERC20(wantAddress).safeTransfer(address(msg.sender), _wantAmt);
}
```
(`BvaultsStrategy`, `0x21125d94…3E0e`; the two lines are shown in [patch/fix.diff](patch/fix.diff). Alpaca's interface
calls the parameter `share`.)

### 2. The next deposit counts the rest as new money

```solidity
function _farm() internal {
    uint256 wantAmt = IERC20(wantAddress).balanceOf(address(this)); // the deposit AND the BUSD left from before
    wantLockedTotal = wantLockedTotal.add(wantAmt);                 // ⚠️ the old BUSD is counted a second time
    ...
    IVault(vaultContractAddress).deposit(wantAmt);
}
```
([BvaultsStrategy.sol:1112-1123](patch/src/BvaultsStrategy.sol#L1112-L1123))

### 3. The bank pays with these numbers

```solidity
uint256 amount = user.shares.mul(wantLockedTotal).div(sharesTotal);
IStrategy(poolInfo[_pid].strategy).withdraw(msg.sender, amount);
```
([BvaultsBank.sol:1090-1104](sources/BvaultsBank_406cfa/BvaultsBank.sol#L1090-L1104))

---

## Root cause — why it was possible

**Two different units were treated as one.** `_wantAmt` is an amount of BUSD. Alpaca's `withdraw(share)` wants ibBUSD.
When ibBUSD was new and worth exactly 1 BUSD, the code gave the correct result. It became wrong as soon as the first
interest arrived.

The mistake alone only moves money: ibBUSD becomes BUSD and stays in the strategy. **The second step makes it dangerous.**
The extra BUSD was already part of `wantLockedTotal`, because only the user's amount was subtracted. `_farm()` adds it
again. The numbers in the trace fit exactly:

| | BUSD |
|---|---:|
| Received from Alpaca in round 1 | 8,016,005.99 |
| Paid to the attacker | −7,804,239.11 |
| **Left in the strategy** | **211,766.88** |
| `wantLockedTotal` in round 2 minus round 1 | **211,766.88** |

After that every share has a higher price on paper, and the first person to withdraw gets real money for it. The other
users pay.

### What is not the cause

- **The formula in `emergencyWithdraw()`.** `shares × wantLockedTotal / sharesTotal` is the usual formula. It gave a wrong
  result because `wantLockedTotal` was wrong. The normal `withdraw()` uses the same numbers.
- **The price of ibBUSD.** It was correct, and the attacker didn't change it.
- **The missing waiting time.** `emergencyWithdraw()` doesn't check how long the money was in the pool. This made it
  possible to do everything in one transaction with a loan. But the books would also grow with slow deposits and
  withdrawals.
- **Reentrancy.** The ten rounds run one after another.

---

## Preconditions

- ibBUSD is worth more than 1 BUSD. This is always true after the first interest payment.
- Pool 13 isn't paused and the attacker isn't on the blacklist.
- A large amount of BUSD. The profit grows with the attacker's part of the pool. A flash loan pays for it.

---

## Attack walkthrough (with on-chain numbers from the trace)

The attack contract repeats two calls ten times ([test/bEarn_exp.sol:55-64](test/bEarn_exp.sol#L55-L64)):

```solidity
for (uint256 i = 0; i < 10; i++) {
    IBVault(bVault).deposit(13, IERC20(underlying).balanceOf(address(this)) - 1);
    IBVault(bVault).emergencyWithdraw(13);
}
```

Each round leaves more than 211,000 BUSD in the strategy. The next round counts them again:

| Round | Deposit (BUSD) | Strategy `wantLockedTotal` | `sharesTotal` | EmergencyWithdraw payout (BUSD) | Net gain (BUSD) |
|---:|---:|---:|---:|---:|---:|
| 1 | 7,804,239.1118 | 119,429,198.386 | 102,662,104.462 | 7,804,239.1118 | −0.0000 |
| 2 | 7,804,239.1118 | 119,640,965.268 | 102,662,104.462 | 7,818,077.2637 | +13,838.1519 |
| 3 | 7,818,077.2637 | 119,853,107.647 | 102,662,104.462 | 7,831,939.9528 | +13,862.6891 |
| 4 | 7,831,939.9528 | 120,065,626.187 | 102,662,104.462 | 7,845,827.2226 | +13,887.2698 |
| 5 | 7,845,827.2226 | 120,278,521.557 | 102,662,104.462 | 7,859,739.1168 | +13,911.8942 |
| 6 | 7,859,739.1168 | 120,491,794.423 | 102,662,104.462 | 7,873,675.6789 | +13,936.5622 |
| 7 | 7,873,675.6789 | 120,705,445.457 | 102,662,104.462 | 7,887,636.9528 | +13,961.2739 |
| 8 | 7,887,636.9528 | 120,919,475.327 | 102,662,104.462 | 7,901,622.9823 | +13,986.0294 |
| 9 | 7,901,622.9823 | 121,133,884.706 | 102,662,104.462 | 7,915,633.8112 | +14,010.8289 |
| 10 | 7,915,633.8112 | 121,348,674.267 | 102,662,104.462 | 7,929,669.4835 | +14,035.6723 |

- In round 1 the attacker gains nothing. The extra BUSD is there, but nobody has counted it twice yet.
- `sharesTotal` stays the same, because each deposit creates the shares that the last withdrawal removed.
- Rounds 1 and 2 are in [output.txt:204-276](output.txt) and [output.txt:398-470](output.txt).

### Profit / loss accounting (BUSD)

| Item | Amount (BUSD) |
|---|---:|
| Flash-loan principal borrowed from Cream | 7,804,239.1118 |
| Final attacker BUSD after 10th `emergencyWithdraw` | 7,929,669.4835 |
| Gross gain over 10 rounds (final − principal) | 125,430.3717 |
| Flash-loan fee repaid to Cream (~0.03%) | −2,341.2717 |
| Total repaid to Cream (principal + fee) | 7,806,580.3835 |
| **Net profit (attacker final BUSD balance)** | **123,089.0999** |

---

## Diagrams

### Sequence of one full attack transaction

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant C as Cream
    participant B as BvaultsBank
    participant S as Strategy
    participant L as Alpaca

    A->>C: borrow 7,804,239 BUSD
    loop 10 rounds
        A->>B: deposit all BUSD
        B->>S: deposit
        S->>L: send all BUSD, also the rest from the last round
        Note over S: wantLockedTotal grows too much
        A->>B: emergencyWithdraw
        B->>S: withdraw 7,804,239 BUSD
        rect rgb(255,235,238)
        S->>L: redeem 7,804,239 ibBUSD
        L-->>S: 8,016,006 BUSD
        end
        S-->>A: 7,804,239 BUSD, the rest stays
    end
    A->>C: repay 7,806,580 BUSD
    Note over A: profit 123,089 BUSD
```

### Where the extra money comes from

```mermaid
flowchart TD
    W["User should get<br/>7,804,239 BUSD"] --> Q{"How many ibBUSD<br/>does the strategy redeem?"}
    Q -->|"correct: 7,598,067"| OK["Gets 7,804,239 BUSD<br/>nothing is left"]
    Q -->|"real code: 7,804,239"| BAD["Gets 8,016,006 BUSD<br/>211,767 are left"]
    BAD --> N["Next deposit: the strategy<br/>counts 211,767 as new money"]
    N --> P["Each share has a higher price<br/>The attacker withdraws more"]

    style OK fill:#c8e6c9,stroke:#2e7d32
    style BAD fill:#fff3e0,stroke:#ef6c00
    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style P fill:#ffcdd2,stroke:#c62828
```

### State of the share price across rounds

```mermaid
flowchart LR
    R1["Round 1<br/>1.1633 BUSD per share"] --> R2["Round 2<br/>1.1654"]
    R2 --> R3["Round 3<br/>1.1675"] --> R10["Round 10<br/>1.1820"]

    style R1 fill:#e3f2fd,stroke:#1565c0
    style R10 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Convert BUSD to ibBUSD before calling Alpaca.** `ibAmount = busdAmount × totalSupply / totalToken`, rounded up. The
   Fix section below does this.
2. **Count only what the user brings.** `deposit()` should add `_wantAmt` to `wantLockedTotal`, not the strategy's whole
   balance.
3. **Use names that show the unit.** `busdAmount` and `ibShares` would have made this mistake easy to see.
4. **Test with a share price that isn't 1.** With a price of exactly 1, every test passes.
5. **Check the books against reality.** Compare `wantLockedTotal` with the BUSD value of the ibBUSD in Alpaca. The two
   numbers should always be close.

---

## Fix

**Convert the BUSD amount to ibBUSD shares before withdrawing from Alpaca.**
`BvaultsStrategy.withdraw()` passed the BUSD amount `_wantAmt` straight to
`FairLaunch.withdraw()` and Alpaca's `Vault.withdraw()`, and both of those take **ibBUSD
shares**. The patch converts `_wantAmt` to shares at the Alpaca vault's own rate
(`_wantAmt * totalSupply / totalToken`, rounded up so the vault still pays out at least
`_wantAmt`) and redeems only that. Nothing else changes: same storage layout, same interface,
and `BvaultsBank` is untouched.

```diff
         if (isAutoComp && !strategyStopped) {
-            IFairLaunch(farmContractAddress).withdraw(address(this), pid, _wantAmt);
-            IVault(vaultContractAddress).withdraw(_wantAmt);
+            uint256 _totalToken = IVault(vaultContractAddress).totalToken();
+            uint256 _ibAmt = _wantAmt.mul(IERC20(vaultContractAddress).totalSupply()).add(_totalToken.sub(1)).div(_totalToken); // want -> ibToken shares, rounded up
+            IFairLaunch(farmContractAddress).withdraw(address(this), pid, _ibAmt);
+            IVault(vaultContractAddress).withdraw(_ibAmt);
         }
```

**Why it stops the exploit.** This is the unit bug:
redeeming `_wantAmt` ibBUSD shares returns about 2.7% more BUSD than `_wantAmt` (ibBUSD is worth
more than 1 BUSD), the strategy pays the bank only `_wantAmt`, and the surplus sits idle until
the next `deposit()`, whose `_farm()` adds the strategy's whole BUSD balance to
`wantLockedTotal`. That is what made `wantLockedTotal` climb while `sharesTotal` stayed flat.
With the conversion, each `emergencyWithdraw` redeems only the ibBUSD its payout is worth, no
surplus is left behind, and the ratio the bank reads does not move between rounds. The same
attack gets back what it deposited (less a wei of rounding per round), cannot pay Cream's
2,341.27 BUSD fee, and the repayment reverts with `BEP20: transfer amount exceeds balance`.
Funded with 10,000 BUSD of its own to cover the fee, the attacker ends with 7,658.73 BUSD: it
loses exactly the fee and gains nothing.

**Provenance.** bEarn's post-mortem
([Medium](https://bearndao.medium.com/bvaults-busd-alpaca-strategy-exploit-post-mortem-and-bearn-s-compensation-plan-b0b38c3b5540),
summarised by [rekt.news](https://rekt.news/bearn-rekt)) puts the cause in the strategy's
`withdraw(address, uint256 wantAmount)`: the amount was treated as BUSD where Alpaca expects
ibBUSD. So the root cause is in `BvaultsStrategy`, not in `BvaultsBank.emergencyWithdraw`;
the bank's live `wantLockedTotal / sharesTotal` pricing is the
standard pattern and only paid out the inflation the strategy created. bEarn's response was
operational (pause, blacklist, and rescue of the stuck funds to a compensation contract, as the
later `BvaultsBank` implementation in [sources/](sources/BvaultsBank_406cfa/BvaultsBank.sol)
shows); no fixed strategy was published, so the code fix is ours.

**Verified with Foundry.** The patched source
([patch/src/BvaultsStrategy.sol](patch/src/BvaultsStrategy.sol)) is compiled with the on-chain
contract's exact compiler settings and etched over the live strategy at the fork block
([patch/runtime/](patch/runtime/0x21125d94cfe886e7179c8d2fe8c1ea8d57c73e0e.hex)).
[test/bEarn_patch.sol](test/bEarn_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2021-05-bEarn_exp --match-path test/bEarn_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: attacker ends with 123,089.10 BUSD |
| `test_vulnerable_emergencyWithdrawLeavesSurplus` (control) | PASS: a 1,000 BUSD deposit + `emergencyWithdraw` leaves 27.13 BUSD of surplus idle in the strategy |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; attacker 0 BUSD; `wantLockedTotal`, `sharesTotal`, staked ibBUSD and Cream's BUSD unchanged |
| `test_patched_fundedLoopGainsNothing` | PASS: with 10,000 BUSD to pay the fee the loop completes; attacker ends with 7,658.73 BUSD, `wantLockedTotal` moves by 10 wei |
| `test_patched_emergencyWithdrawPaysDepositWithoutSurplus` (functionality) | PASS: 1,000 BUSD in, 999.999999999999999999 BUSD out, 0 BUSD left idle in the strategy |
| `test_patched_depositThenWithdrawAll` (functionality) | PASS: 5,000 BUSD deposit, `withdrawAll` after the unstaking freeze returns 4,999.999999999999999999 BUSD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" jumps to the share conversion in
`BvaultsStrategy.withdraw()`, the first time `emergencyWithdraw` reaches it.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2021-05-bEarn_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 7,457,124 is from ~May 2021). `foundry.toml`
  uses `https://bsc-mainnet.public.blastapi.io`; most pruned public BSC RPCs will fail with
  `header not found` / `missing trie node` at this height.
- Result: `[PASS] testExploit()` with the attacker's BUSD balance going from 0 to **123,089.099971**.

Expected tail:

```
Ran 1 test for test/bEarn_exp.sol:bEarn
[PASS] testExploit() (gas: 3605577)
Logs:
  Attacker Before exploit BUSD Balance: 0.000000000000000000
  Attacker After exploit BUSD Balance: 123089.099970958434986685

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: bEarn DAO post-mortem — https://bearndao.medium.com/bvaults-busd-alpaca-strategy-exploit-post-mortem-and-bearn-s-compensation-plan-b0b38c3b5540 ; SlowMist Hacked — https://hacked.slowmist.io/ (bEarn / Alpaca strategy, BSC).*
