# LIBERO — a 10% referral bonus is paid from a payer's balance on dividends the claimer self-funds and claims in the same transaction

> **Vulnerability classes:** vuln/logic/self-funded-reward · vuln/access-control/unprotected-function · vuln/defi/reward-manipulation
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 140,655,442 and `[PASS] testExploit` plus `[PASS] testControl_NoReferralBonusNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **73,531,384.292141924604353675 LIBERO** drained from the referral-bonus payer in this transaction (it held 2,637,046,619.27; left with 2,563,515,234.97). The attacker kept **1.298651937590782138 WBNB** (the remainder of the round trip, sent out as BNB). The seedless Playground nets the same 1.298651937 WBNB. |
| **Vulnerable contract** | XLibera_v2 Bank [`0xC6631cf07DCEA65C51E54bb7bcdacFeea0E10174`](https://bscscan.com/address/0xc6631cf07dcea65c51e54bb7bcdacfeea0e10174) (`claimReferralBonus`, implementations unverified) |
| **Victim** | Referral-bonus payer [`0x87e4e0Bb89a7Ed3398690D939512E2F87148c783`](https://bscscan.com/address/0x87e4e0bb89a7ed3398690d939512e2f87148c783) (holds the LIBERO the bonuses are paid from) |
| **Attack tx** | [`0xce5e88907a257ae333860d6b83f81a49deca7525b5b0a0c1b238a6ebd439b9ce`](https://bscscan.com/tx/0xce5e88907a257ae333860d6b83f81a49deca7525b5b0a0c1b238a6ebd439b9ce) |
| **Chain / block / date** | BNB Chain / fork block **140,655,442** (one block before the attack tx) / 2026-12-21 |

## TL;DR

XLibera pays a referral bonus whenever a holder claims its LIBERO dividends: the five accounts above the claimer in the referral chain are credited 5%, 2.5%, 1%, 1% and 0.5% of whatever was claimed — 10% in total — and `claimReferralBonus()` pays that **out of a payer address's own LIBERO balance**. The bonus is a flat percentage of the claimed dividend, with **no check that the dividend came from protocol revenue** and **no lock-up** between locking, claiming the dividend, and claiming the bonus.

Because dividends are distributed by voting power, and anyone can top up the LIBERO dividend tracker just by transferring LIBERO into it, the "dividend" can be entirely self-funded and claimed back in the same transaction. The attacker makes a tiny KOL/SOL Cake-LP, locks almost all of it as a single staker sitting under five self-made lockers chained as each other's referrers, buys 735M LIBERO straight into the dividend tracker, claims it all back through the staker, and then has the five referrers call `claimReferralBonus()` — collecting 10% of the self-funded 735M, i.e. **73,531,384 LIBERO, from the payer**. LIBERO only moves to or from fee-exempt addresses, so every LIBERO leg is routed through `0x1f61…`, an existing fee-exempt helper whose `0x3841ee79(token, amount, to)` sells its balance on PancakeSwap for the caller.

Reproduction: one PancakeSwap V3 flash-loaned round trip skims 73.53M LIBERO from the payer and nets **1.2987 WBNB** after repaying the loan. The negative control runs the identical buy-claim-sell round trip **without** the `claimReferralBonus()` step: it touches the payer for nothing and *loses* 0.411 WBNB to swap and token fees — so the referral bonus is the entire source of the gain.

## The call

The bank's referral bonus (behaviour reconstructed from the trace; implementations are not verified) does, in essence:

```solidity
function claimReferralBonus() external {                 // permissionless
    uint256 bonus = referralBonus[msg.sender];           // 10% of a dividend this account's downline just claimed
    referralBonus[msg.sender] = 0;
    // @> paid from the payer's own balance, no provenance or lock-up check
    LIBERO.transferFrom(payer, msg.sender, bonus);
}
```

The `referralBonus[]` credit is accrued when a referred account claims its dividends — and that dividend can be LIBERO the attacker transferred into the tracker moments earlier and claimed straight back through a self-staked lock. Nothing requires the dividend to have accrued from protocol fees, and nothing requires any time to pass between lock, claim and bonus, so the whole lock → inject → claim → bonus loop fits in one transaction.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as FlashPool
    participant L as Lock
    participant B as Bank
    participant P as Payer
    participant S as Seller
    A->>F: flash loan 373 WBNB
    A->>L: lock LP as staker under five referrers
    A->>B: buy LIBERO into tracker then claim it back
    loop five referrers
        A->>B: claimReferralBonus
        B->>P: pay ten percent bonus in LIBERO
    end
    A->>S: sell all the LIBERO for WBNB
    A->>F: repay flash loan
```

## Fix

**Require the referred stake to age before any referral bonus accrues, so a same-transaction lock → inject → claim → bonus pays nothing.** The one-point change gates `claimReferralBonus()` on a minimum holding period measured from when the referred position was locked:

```diff
 function claimReferralBonus() external {
+    // The referred position must have been locked for at least the cliff before its
+    // referral bonus can be paid, so a lock/inject/claim/bonus loop inside one
+    // transaction (or one block) accrues nothing.
+    require(block.timestamp >= referralLockStart[msg.sender] + REFERRAL_CLIFF, "referral: too new");
     uint256 bonus = referralBonus[msg.sender];
     referralBonus[msg.sender] = 0;
     LIBERO.transferFrom(payer, msg.sender, bonus);
 }
```

**Why it stops the exploit.** The drain needs the entire lock → inject-dividend → claim → bonus sequence to execute atomically in one transaction. With a non-zero `REFERRAL_CLIFF` (say a day or more), the five referrers the attacker spins up and locks in the same transaction have `referralLockStart == block.timestamp`, so the guard fails and no bonus moves out of the payer. The round trip then reduces to a large self-sandwiched buy and sell plus the flash-loan repayment, which nets a loss — exactly the negative-control result. Honest referrers, whose stake has been locked for longer than the cliff, are unaffected.

An equally valid fix is to **accrue referral bonuses only from protocol-distributed dividends**, never from LIBERO transferred directly into the tracker, so self-funded "dividends" credit no referral bonus; and to **cap the bonus to a dedicated referral pool funded by fees** rather than paying it from an arbitrary balance. The lock-age cliff above is the smallest change that breaks the single-transaction exploit.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2136153808321536208). The XLibera bank, lock and dividend-tracker implementations are **not verified** on BscScan, so the function and patch above are reconstructed from the on-chain trace, not source the project is known to have shipped. No fixed redeploy was found.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-LIBERO_exp -vv
```

`testExploit` asserts the referral-bonus payer loses exactly 73,531,384.292141924604353675 LIBERO and the attacker nets 1.298651937590782138 WBNB. `testControl_NoReferralBonusNoProfit` runs the same buy-claim-sell round trip without `claimReferralBonus()` and asserts the payer is untouched and the round trip loses money, isolating the referral bonus as the sole source of profit.
