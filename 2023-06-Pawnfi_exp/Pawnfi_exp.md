# Pawnfi `ApeStaking` Exploit — The Contract Staked Other People's ApeCoin and Booked It to the Caller

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/logic/missing-check · vuln/accounting/double-count

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated PoCs that do not
> compile under a single `forge build`, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_ApeStaking.sol](sources/ApeStaking_85018C/contracts_ApeStaking.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About $820K in all attack transactions (public reports). In this reproduction the attacker ends with **5,627.68 APE and 102.31 ETH** |
| **Vulnerable contract** | `ApeStaking`, function `depositAndBorrowApeAndStake()` — implementation [`0x85018CF6F53c8bbD03c3137E71F4FCa226cDa92C`](https://etherscan.io/address/0x85018CF6F53c8bbD03c3137E71F4FCa226cDa92C#code), behind the proxy `0x0B89032E2722b103386aDCcaE18B2F5D4986aFa0` |
| **Victims** | People who had lent their APE to Pawnfi. The APE lay for a moment in the **P-BAYC** contract `0x5f0A4a59C8B39CDdBCf0C683a6374655b4f5D76e` |
| **Attacker EOA** | [`0x8f7370d5d461559f24b83ba675b4c7e2fdb514cc`](https://etherscan.io/address/0x8f7370d5d461559f24b83ba675b4c7e2fdb514cc) |
| **Attacker contract** | [`0xb618d91fe014bfcb9c8d440468b6c78e9ada9da1`](https://etherscan.io/address/0xb618d91fe014bfcb9c8d440468b6c78e9ada9da1) |
| **Attack tx** | [`0x8d3036371ccf27579d3cb3d4b4b71e99334cae8d7e8088247517ec640c7a59a5`](https://etherscan.io/tx/0x8d3036371ccf27579d3cb3d4b4b71e99334cae8d7e8088247517ec640c7a59a5) |
| **Chain / fork block / date** | Ethereum mainnet / 17,496,619 / June 16–17, 2023 |
| **Compiler** | Source `^0.8.10` (PoC built with Solc 0.8.34 in the isolated project) |
| **Bug class** | Missing check: the amount that is staked for a user isn't compared with the amount that the user pays or borrows |
| **Reference** | SolidityScan — https://blog.solidityscan.com/pawnfi-hack-analysis-38ac9160cbb4 |

---

## TL;DR

Pawnfi let owners of a Bored Ape NFT stake ApeCoin (APE) for it and earn rewards. The function takes two kinds of
numbers: how much APE the user **pays or borrows**, and how much APE should be **staked** for them. **It never compared these
numbers.** So the attacker said: "I pay 0. Please stake 10,094 APE for me." The contract used APE that lay in it for others
and wrote down: this stake belongs to the attacker. Then the attacker withdrew the stake and got the APE.

1. 206,227 APE lie in the P-BAYC contract.
2. The attacker borrows 200,000 APE with a flash loan. They use it as collateral and borrow one Bored Ape, number 9829, and
   102.31 ETH ([output.txt:2388](output.txt)).
3. They call `depositAndBorrowApeAndStake()` with **payment 0 and stake 10,094** ([output.txt:2535](output.txt)). The APE come from
   P-BAYC ([output.txt:2563](output.txt)).
4. They call `withdrawApeCoin()` and receive the 10,094 APE ([output.txt:2631](output.txt)).
5. They repeat this 20 times and then take the last 4,347.68 APE. P-BAYC is empty.
6. They repay the flash loan with this APE. They keep **5,627.68 APE and 102.31 ETH** ([output.txt:5001-5006](output.txt)). The
   collateral stays behind.

---

## Background — what `ApeStaking` does

- **ApeCoinStaking** is the official staking contract. You can stake APE for a Bored Ape NFT, at this time at most 10,094 APE
  for each. It takes the APE from the owner of the NFT.
- **P-BAYC** is Pawnfi's contract that holds the NFTs of its users. So for the official contract, P-BAYC is the owner, and the
  APE always comes from the balance of P-BAYC.
- **ApeStaking** is Pawnfi's manager. It brings the APE of a user to P-BAYC, tells P-BAYC to stake it, and remembers which user
  staked for which NFT.

A user can pay with their own APE (`cashAmount`), or they can borrow it from Pawnfi's APE pool (`borrowAmount`). In both
cases the APE goes to P-BAYC first and is then staked.

> The reproduction gives 206,227.68 APE to P-BAYC with `deal()`. In the real transaction, `ApeStaking` had borrowed this amount
> from the APE pool and sent it to P-BAYC, but it wasn't staked. This is the same missing check: here the borrowed amount was
> larger than the stake.

---

## The vulnerable code

```solidity
if(stakingInfo.borrowAmount > 0) {
    ...
    IERC20Upgradeable(apeCoin).safeTransfer(ptokenStaking, stakingInfo.borrowAmount);      // borrowed APE to P-BAYC
}
if(stakingInfo.cashAmount > 0) {
    IERC20Upgradeable(apeCoin).safeTransferFrom(userAddr, ptokenStaking, stakingInfo.cashAmount);  // own APE to P-BAYC
}
...
(uint256 nftAmount, uint256 nftPairAmount) = _storeUserInfo(userAddr, stakingInfo.nftAsset, _nfts, _nftPairs);
// ⚠️ nobody checks that nftAmount + nftPairAmount == borrowAmount + cashAmount
if(_nfts.length > 0) {
    IPTokenApeStaking(ptokenStaking).depositApeCoin(nftAmount, _nfts);                     // stakes APE of P-BAYC
}
```
([contracts_ApeStaking.sol:320-353](sources/ApeStaking_85018C/contracts_ApeStaking.sol#L320-L353))

`_nfts` comes from the caller. It contains the amount to stake.

---

## Root cause — why it was possible

**The contract trusted two numbers from the same user and didn't compare them.** All APE in P-BAYC looks the same. If P-BAYC has
APE from somebody else, the call works, and the stake is booked to the caller.

| One round | P-BAYC | Attacker |
|---|---:|---:|
| `depositAndBorrowApeAndStake` with payment 0 and stake 10,094 | −10,094 APE | owns a stake of 10,094 APE |
| `withdrawApeCoin` | 0 | **+10,094 APE** |

### What is not the cause

- **`setCollectRate()`.** The attacker called this function and set their rate to 100% ([output.txt:2100](output.txt)). An older
  version of this page said that this was the bug. It isn't. Every user may choose **their own** rate. It only decides in which
  form they get their money: as APE, or as a deposit in the APE pool in their name. With another rate the attacker gets the same
  value. After the attack, Pawnfi changed the contract, and this function still works for everyone.
- **The ETH loan.** The attacker borrowed 102.31 ETH against 200,000 APE. This collateral was real and stayed at
  Pawnfi. The trick is that the attacker repaid the flash loan with stolen APE and could therefore leave the collateral
  behind.
- **The official ApeCoinStaking contract.** It did what P-BAYC asked for.

---

## Preconditions

- P-BAYC has APE that isn't staked.
- The attacker controls an NFT that is held by P-BAYC. They borrowed one inside the same transaction.
- 200,000 APE for one transaction. A Uniswap V3 flash loan gives them for a fee of 600 APE.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Flash loan of 200,000 APE | +200,000 APE | [output.txt:1657](output.txt) |
| 2 | Deposit the APE and use the receipt as collateral | −200,000 APE | [output.txt:1673](output.txt), [output.txt:1775](output.txt) |
| 3 | Borrow 1,005 P-BAYC and change them into a real NFT | Bored Ape #9829 | [output.txt:1838](output.txt), [output.txt:2067](output.txt) |
| 4 | `setCollectRate(100%)` | the attacker will be paid in APE | [output.txt:2100](output.txt) |
| 5 | Give the NFT to Pawnfi, without any stake | the attacker may now stake for #9829 | [output.txt:2107](output.txt) |
| 6 | Borrow ETH against the collateral | +102.31 ETH | [output.txt:2388](output.txt) |
| 7 | **Stake 10,094 APE, pay 0** | the APE comes from P-BAYC | [output.txt:2535](output.txt), [output.txt:2563](output.txt) |
| 8 | Withdraw the stake | +10,094 APE | [output.txt:2631](output.txt) |
| 9 | Repeat steps 7 and 8, 20 rounds in all | +201,880 APE in total | from [output.txt:2652](output.txt) |
| 10 | One more round with the rest of P-BAYC | +4,347.68 APE | [output.txt:4873](output.txt) |
| 11 | Repay the flash loan | −200,600 APE | — |

---

## Profit / loss accounting

| APE | |
|---|---:|
| Taken from P-BAYC | +206,227.68 |
| Flash loan, put into the collateral | +200,000 − 200,000 |
| Flash loan repaid, with the fee | −200,600.00 |
| **Rest** | **+5,627.68 APE** |

In addition the attacker keeps the 102.31 ETH that they borrowed. They will not repay it, because the collateral was in fact paid
with stolen APE.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant S as ApeStaking
    participant P as P-BAYC
    participant Y as ApeCoinStaking

    Note over P: holds 206,228 APE of other people
    A->>S: stake 10,094 APE for ape 9829, I pay 0
    rect rgb(255,235,238)
    Note over S: doesn't compare 0 with 10,094
    S->>P: stake 10,094 APE
    P->>Y: 10,094 APE
    Note over S: writes down: this stake belongs to the attacker
    end
    A->>S: withdraw my stake
    Y-->>S: 10,094 APE
    S-->>A: 10,094 APE
    Note over A,Y: 20 rounds, then the rest
```

### The missing comparison

```mermaid
flowchart TD
    I["User says:<br/>I pay X, stake Y for me"] --> Q{"Does the contract<br/>check X = Y?"}
    Q -- "No (original)" --> B["X = 0, Y = 10,094 works<br/>APE of others is staked"]
    Q -- "Yes (fixed)" --> G["X = 0, Y = 10,094 fails"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
```

### What the attacker's own rate decides

```mermaid
flowchart LR
    W["10,094 APE<br/>come back"] --> R{"Rate of<br/>this user"}
    R -- "100%" --> D["paid as APE"]
    R -- "0%" --> M["deposited in the APE pool<br/>in the user's name"]
    D --> U["Same user,<br/>same value"]
    M --> U

    style U fill:#e3f2fd,stroke:#1565c0
```

---

## Why each magic number

- **10,094 APE**: the highest stake for one Bored Ape at this time. The attacker reads it from the official contract.
- **20 rounds and one more**: 20 × 10,094 = 201,880. The rest is 4,347.68.
- **1,005 P-BAYC**: 1,000 for one NFT plus a fee of 5.
- **200,000 APE**: enough collateral for the NFT and for the ETH. And it is less than the 206,227 APE that they can steal to repay
  it.

---

## Remediation

1. **Compare the two numbers.** The stake must be equal to the APE that the user pays or borrows in the same call. See the Fix
   section.
2. **Don't mix the money of different users in one balance** without writing down who owns what. A contract should know
   which part of its balance is free.
3. **Never leave borrowed money lying around.** If the APE is borrowed for a stake, it must be staked at once and completely.
4. **Test with "wrong" combinations**: payment 0 and a large stake, a large payment and stake 0. Both must fail.

---

## Fix

**Only stake the ApeCoin the caller supplied in this call.** `depositAndBorrowApeAndStake()` now
requires `borrowAmount + cashAmount` (the APE the caller borrows or pays in this call, both sent to
the P-Token) to equal `nftAmount + nftPairAmount` (the APE it then stakes). This is
one `require` on the line that was blank between `_storeUserInfo()` and the
staking calls: no line shift, no storage layout change, no interface change. `setCollectRate()`
is left as it is.

```diff
         (uint256 nftAmount, uint256 nftPairAmount) = _storeUserInfo(userAddr, stakingInfo.nftAsset, _nfts, _nftPairs);
-
+        require(stakingInfo.borrowAmount + stakingInfo.cashAmount == nftAmount + nftPairAmount, "amount");
         // 3, deposit bayc or mayc pool
         if(_nfts.length > 0) {
             IPTokenApeStaking(ptokenStaking).depositApeCoin(nftAmount, _nfts);
```

**Why it stops the exploit.** Each loop iteration asks to stake 10,094 APE for BAYC #9829 with
`cashAmount = 0` and `borrowAmount = 0`. The original code staked it anyway: `ApeCoinStaking.depositBAYC`
pulled the 10,094 APE from the P-BAYC contract's balance, and `withdrawApeCoin()` then credited it to
the caller. Now the first such call reverts with `amount` before anything is staked. The revert
unwinds the whole flash-loan transaction, so P-BAYC keeps its 206,227.68 APE and the 102.3 ETH
`CEther` borrow is undone. A stake the caller pays for still works, and withdrawing it returns
exactly that APE. The collect rate is not the cause: below 100% it only decides whether the
withdrawn APE is paid out as APE or re-deposited into the APE pool on the caller's behalf
(`mintBehalf`), and in both cases it is credited to the caller.

**Provenance.** Pawnfi published no post-mortem with code. SolidityScan's
[analysis](https://blog.solidityscan.com/pawnfi-hack-analysis-38ac9160cbb4) describes the cause as
APE sitting in the P-Token contract being staked by a later `depositAndBorrowApeAndStake()` call and
recorded as the attacker's own stake. Pawnfi upgraded the `ApeStaking` proxy at block 17,499,456
([tx](https://etherscan.io/tx/0x3add6981a95fb118ad98235fac0b208f967214208397e75cdda78122ccdb66a9))
to implementation [`0x23de…6493`](https://etherscan.io/address/0x23ded16faefcb073ccdffe12bccf380327b96493#code),
which is not verified, so its fix cannot be read. It keeps the same external functions, and
`setCollectRate(1e18)` from an arbitrary address still succeeds on it, so Pawnfi did not put the
setter behind access control. The patch here is ours. P-BAYC held no APE before the attack transaction. Etherscan's token transfers
show `ApeStaking` borrowing 206,227.68 APE from the sAPE pool and sending it to P-BAYC inside the
attack transaction; the PoC replaces that step with `deal()`. The new `require` also rejects that
step: P-BAYC only ever sent APE to `ApeCoinStaking` in 10,094 APE stakes (and one final 4,347.68),
so the 206,227.68 APE borrow was not matched by an equal stake in the same call.

**Verified with Foundry.** The patched source ([patch/src/contracts/ApeStaking.sol](patch/src/contracts/ApeStaking.sol))
is compiled with the on-chain contract's exact settings (solc 0.8.17, optimizer 200 runs; the
original source reproduces the deployed bytecode) and etched over the implementation
`0x8501…a92C` that the proxy delegatecalls into
([patch/runtime/](patch/runtime/0x85018cf6f53c8bbd03c3137e71f4fca226cda92c.hex)).
[test/Pawnfi_patch.sol](test/Pawnfi_patch.sol) runs the PoC's attack, moved into its own contract,
against both versions at the PoC's fork block, with the PoC's `deal()` of 206,227.68 APE into P-BAYC:

```bash
_shared/run_poc.sh 2023-06-Pawnfi_exp --match-path test/Pawnfi_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_unfundedStakesDrainPBayc` (control, original code) | PASS: P-BAYC APE 206,227.68 → 0; attacker keeps 5,627.68 APE and 102.31 ETH after repaying the flash loan |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `amount`; P-BAYC keeps 206,227.68 APE, attacker ends with 0 APE and 0 ETH, `CEther` cash unchanged |
| `test_patched_fundedStakeAndWithdrawStillWork` (functionality) | PASS: a user who pays 10,094 APE stakes it for BAYC #9829 and gets exactly 10,094 APE back on withdraw; P-BAYC's balance is untouched |
| `test_patched_partlyFundedStakeReverts` (functionality) | PASS: staking 10,094 APE while paying only 1,000 reverts with `amount` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `ApeStaking`. "Go to the fix" jumps to the `require` in the first
loop iteration's `depositAndBorrowApeAndStake()` call, where the run reverts.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many unrelated
PoCs that fail to compile under `forge test`'s whole-project build):

```bash
_shared/run_poc.sh 2023-06-Pawnfi_exp --mt testExploit -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (fork block 17,496,619). The PoC restores the
  P-BAYC APE balance with `deal(...)` (see the note in the Background section) so the staking deposit does
  not revert with `ERC20: transfer amount exceeds balance`.
- Result: `[PASS] testExploit()` — attacker ends with ~102.31 ETH and ~5,627.68 APE.

Expected tail:

```
  Attacker ETH balance after attack: 102.306728072590094735
  Attacker APE balance after attack: 5627.682165404022135955
  Attacker isAPE balance after attack: 0.48856804
Suite result: ok. 1 passed; 0 failed; 0 skipped
```
