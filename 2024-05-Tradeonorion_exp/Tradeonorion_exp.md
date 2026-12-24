# Orion Protocol Exploit — One Debt Was Written Down Three Times, and Then One Deposit Counted Three Times

> **Vulnerability classes:** vuln/accounting/double-count · vuln/logic/missing-state-update · vuln/logic/incorrect-state-transition

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [LibAtomic](sources/LibAtomic_956036/contracts_libs_LibAtomic.sol),
> [ExchangeWithAtomic](sources/ExchangeWithGenericSwap_C662ce/contracts_ExchangeWithAtomic.sol),
> [OrionVault](sources/ExchangeWithGenericSwap_C662ce/contracts_OrionVault.sol),
> [MarginalFunctionality](sources/MarginalFunctionality_C619Cd/contracts_libs_MarginalFunctionality.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$645K** — drained from the Orion Exchange vault as **498,921.92 ORN + 79.90 BNB + 62,444.73 XRP + 17,844.69 BUSDT** |
| **Vulnerable contract** | Orion `ExchangeWithAtomic` (proxy) — [`0xe9d1D2a27458378Dd6C6F0b2c390807AEd2217Ca`](https://bscscan.com/address/0xe9d1D2a27458378Dd6C6F0b2c390807AEd2217Ca#code) |
| **Vulnerable logic** | `OrionVault.requestReleaseStake()` — implementation [`0xC662cea3D8d6660CA97Fb9Ff98122DA69A199CD8`](https://bscscan.com/address/0xC662cea3D8d6660CA97Fb9Ff98122DA69A199CD8#code) |
| **Victim** | Orion Exchange vault (pooled user deposits); flash liquidity from PancakeV3 `BUSDT` pair `0x36696169C63e42cd08ce11f5deeBbCeBae652050` |
| **Attacker EOA** | [`0x51177db1ff3b450007958447946a2eee388288d2`](https://bscscan.com/address/0x51177db1ff3b450007958447946a2eee388288d2) |
| **Attacker contract** | [`0xf8bfac82bdd7ac82d3aeec98b9e1e73579509db6`](https://bscscan.com/address/0xf8bfac82bdd7ac82d3aeec98b9e1e73579509db6) |
| **Attack tx** | [`0x660837a1640dd9cc0561ab7ff6c85325edebfa17d8b11a3bb94457ba6dcae18c`](https://app.blocksec.com/explorer/tx/bsc/0x660837a1640dd9cc0561ab7ff6c85325edebfa17d8b11a3bb94457ba6dcae18c) |
| **Chain / block / date** | BSC / 39,104,878 / May 28, 2024 |
| **Compiler** | Solidity 0.8.15 (Orion contracts) |
| **Bug class** | Missing update: a debt is repaid, but its entry stays in the list of debts. Later the same balance is counted once for each old entry |

---

## TL;DR

On the Orion exchange, your balance of a token can be below zero. Then you have a **debt**, and the exchange writes the
token into a list of your debts. When you pay it back, the entry must be deleted. **One function forgot this:**
`requestReleaseStake()`. The attacker used it to get three entries for the same small ORN debt. Later they had a large
**positive** ORN balance. The exchange still went through the list and added this balance once for each old entry. So 1.96 million
ORN counted almost three times, and the exchange allowed far too large withdrawals.

1. With an account called alice, the attacker makes a debt of 0.1 ORN, repays it with `requestReleaseStake()`, and makes it again.
   After a few steps the list has **three entries** for one debt ([output.txt:238-449](output.txt)).
2. They borrow 4,000,000 BUSDT with a flash loan and deposit them with a second account.
3. The second account sends 1,963,756 ORN to alice ([output.txt:491-525](output.txt)). It doesn't have them, so it gets a debt. This is
   allowed, because the BUSDT are its collateral.
4. Alice's list still has two old ORN entries. The exchange counts her ORN **three times**.
5. She sends away 4,019,844.69 BUSDT, 498,921.93 ORN, 79.90 BNB and 62,444.73 XRP. The attacker withdraws all this
   ([output.txt:556-708](output.txt)), repays the loan and keeps about **$645,000**.

---

## Background — what Orion Exchange does

Users deposit tokens, and the exchange writes their balances into its own books. It allows **margin**: you may owe one token if your
other tokens are worth enough.

After each risky step, `checkPosition(user)` calculates:

```
position = value of all deposits (with a discount)
         + value of every entry in the list of debts     <- these values are normally negative
```

The position must not be negative.

`redeemAtomic()` moves an amount from one account to another. The sender must sign it. This function belongs to swaps between
blockchains. The attacker owns both accounts, so they can sign everything.

You can also **stake** ORN. `lockStake()` takes ORN from your balance, and `requestReleaseStake()` gives them back.

---

## The vulnerable code

### 1. The debt is repaid, but the list isn't updated

```solidity
function requestReleaseStake() public {
    address user = _msgSender();
    Stake storage stake = stakingData[user];
    assetBalances[user][address(_orionToken)] += int192(uint192(stake.amount));   // -0.1 ORN becomes 0
    emit LibExchange.BalanceChange(user, address(_orionToken), int192(uint192(stake.amount)));
    stake.amount = 0;                                  // ⚠️ the entry in liabilities[user] stays
    stake.phase = StakePhase.NOTSTAKED;
}
```
([OrionVault.sol:42-49](sources/ExchangeWithGenericSwap_C662ce/contracts_OrionVault.sol#L42-L49))

A normal deposit calls `updateLiability()` at this place.

### 2. The check adds the balance once for each entry

```solidity
for (uint256 i = 0; i < liabilitiesLength; i++) {
    Liability storage liability = liabilities[user][i];
    int192 balance = assetBalances[user][liability.asset];
    ...
    int192 liabilityValue = int192((int256(balance) * int256(uint256(price))) / 1e8);
    weightedPosition += liabilityValue;    //already negative since balance is negative   ⚠️ not true any more
```
([MarginalFunctionality.sol:131-142](sources/MarginalFunctionality_C619Cd/contracts_libs_MarginalFunctionality.sol#L131-L142))

---

## Root cause — why it was possible

**The books are kept in two places, the balance and the list of debts, and one function changes only the first.**

| Alice's step | ORN balance | Entries in the list |
|---|---:|---:|
| Start | 0 | 0 |
| Send 0.1 ORN away | −0.1 | 1 |
| **`requestReleaseStake()`** | 0 | **1, should be 0** |
| Send 0.1 ORN away again | −0.1 | 2 |
| Deposit, stake, send, **release**, send | −0.1 | **3** |
| Receive 1,963,756 ORN | +1,963,756 | **2** (one entry is deleted) |

Two entries for a debt that doesn't exist. Each of them adds `+1,963,756 ORN` to her position. The first real order for her
4,019,844.69 BUSDT is worth about 2.81 million ORN. With correct books it fails, because she has less than 1.96 million.

### What is not the cause

- **`checkPosition()` skipped by an empty list.** An older version of this page said that alice's list was empty and that no check ran.
  It is the opposite: the list was **too long**. The check ran and got a wrong result.
- **`redeemAtomic()` without an upper limit.** You may send more than you have. This is the idea of margin, and
  `checkPosition()` is there to limit it.
- **Forged signatures.** The attacker signed with their own accounts.

---

## Preconditions

- An account can have a debt in ORN and a stake in ORN at the same time.
- `requestReleaseStake()` works while there is a debt. A comment in the code says that this should be impossible.
- The exchange holds enough tokens of other users.
- Collateral for the second account. The flash loan gives it.

---

## Attack walkthrough (with on-chain numbers from the trace)

The attacker uses two accounts, **alice** (`0x3288…dac6`) and **attacker** (`0xBff5…fd8b`), and one contract that receives the money.

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Alice deposits 1 BUSDT and 0.1 ORN and stakes the 0.1 ORN | balance 0 ORN | [output.txt:169-235](output.txt) |
| 2 | Alice → attacker, 0.1 ORN | alice −0.1 ORN; entry 1 | [output.txt:238-269](output.txt) |
| 3 | **`requestReleaseStake()`** | alice 0 ORN; entry 1 stays | [output.txt:270-277](output.txt) |
| 4 | Alice → attacker, 0.1 ORN | alice −0.1 ORN; entry 2 | [output.txt:278-311](output.txt) |
| 5 | The same again with new ORN | three entries | [output.txt:312-449](output.txt) |
| 6 | Flash loan of 4,000,000 BUSDT, deposited for the attacker's account | collateral | [output.txt:452-490](output.txt) |
| 7 | Attacker → alice, **1,963,756.016 ORN** | alice has ORN, the attacker's account has a debt | [output.txt:491-525](output.txt) |
| 8 | Alice → contract, **4,019,844.69 BUSDT**, and withdraw | allowed, because her ORN count three times | [output.txt:526-571](output.txt) |
| 9 | Alice → contract, **498,921.93 ORN**, and withdraw | | [output.txt:572-614](output.txt) |
| 10 | Alice → contract, **79.90 BNB**, and withdraw | | [output.txt:620-657](output.txt) |
| 11 | Alice → contract, **62,444.73 XRP**, and withdraw | | [output.txt:659-708](output.txt) |
| 12 | Repay 4,002,000 BUSDT | | [output.txt:709-714](output.txt) |

### Profit / loss accounting

| Token | Profit of the attacker ([output.txt:6-14](output.txt)) |
|---|---:|
| ORN | 498,921.93 |
| BNB | 79.90 |
| XRP | 62,444.73 |
| BUSDT | 4,019,844.69 − 4,002,000 = 17,844.69 |
| **Total** | **about $645,000** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant L as Alice
    participant E as Orion exchange
    participant T as Attacker's account

    L->>E: send 0.1 ORN (debt)
    Note over E: list of debts: ORN
    L->>E: requestReleaseStake(), debt repaid
    rect rgb(255,235,238)
    Note over E: the entry isn't deleted
    end
    L->>E: send 0.1 ORN again, and one more round
    Note over E: list of debts: ORN, ORN, ORN
    T->>E: deposit 4,000,000 BUSDT (flash loan)
    T->>L: 1,963,756 ORN
    Note over E: list of debts: ORN, ORN
    rect rgb(255,235,238)
    L->>E: send 4,019,845 BUSDT and more
    Note over E: her ORN count three times,<br/>the check says OK
    end
    L->>E: withdraw everything
```

### How the check counts

```mermaid
flowchart TD
    B["Alice: +1,963,756 ORN"] --> C["As a deposit: once"]
    B --> E1["Old debt entry 1:<br/>counted again"]
    B --> E2["Old debt entry 2:<br/>counted again"]
    C --> S["Position looks<br/>almost three times as good"]
    E1 --> S
    E2 --> S

    style C fill:#c8e6c9,stroke:#2e7d32
    style E1 fill:#ffcdd2,stroke:#c62828
    style E2 fill:#ffcdd2,stroke:#c62828
    style S fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Update the list of debts when a stake is released**, exactly like for a deposit. See the Fix section.
2. **Change balances in one function only.** This function updates the balance and the list together. Then nobody can forget one of
   them.
3. **Never write the same token into the list twice.** Check this before adding an entry.
4. **Don't trust a comment like "already negative".** Check it: a positive balance must never be counted as a debt.
5. **Test rules like "number of entries = number of negative balances"** after every random sequence of calls.

---

## Fix

**Keep the liability list in sync when a stake is released.** `requestReleaseStake()` now
remembers whether the user's ORN balance was negative and, if it was, calls
`MarginalFunctionality.updateLiability` after crediting the stake, exactly as the exchange's own
`generalDeposit()` does. A repaid ORN liability is removed (a partly repaid one is reduced).
No storage variable, function signature or other code path changes.

```diff
 	function requestReleaseStake() public {
 		address user = _msgSender();
 		Stake storage stake = stakingData[user];
+		bool wasLiability = assetBalances[user][address(_orionToken)] < 0;
 		assetBalances[user][address(_orionToken)] += int192(uint192(stake.amount));
 		emit LibExchange.BalanceChange(user, address(_orionToken), int192(uint192(stake.amount)));
+		if (wasLiability)
+			MarginalFunctionality.updateLiability(
+				user,
+				address(_orionToken),
+				liabilities,
+				uint112(stake.amount),
+				assetBalances[user][address(_orionToken)]
+			);
 		stake.amount = 0;
 		stake.phase = StakePhase.NOTSTAKED;
 	}
```

**Why it stops the exploit.** The trace shows what alice's setup really does to the liability
list. The first `redeemAtomic` takes her ORN from 0 to -0.1 and `_updateBalance` pushes an ORN
liability. The original `requestReleaseStake()` puts the balance back to 0 but leaves the entry,
so the next debit (0 to -0.1 again) pushes a second ORN entry; after the second
stake/redeem/release round alice has **three** ORN entries for a single -0.1 ORN balance. When
the attacker key credits her ~1,963,756 ORN, `updateLiability` removes only one entry, and
`calcLiabilities` then adds `balance * price` for each of the two left over: her ORN counts as
collateral three times, which is what lets her move out 4,019,844.69 BUSDT, 498,921.93 ORN,
79.90 BNB and 62,444.73 XRP. With the patch every release removes the entry it repays: alice ends
the setup with one ORN entry, the 1.96M ORN credit removes it, and the first drain order (4,019,844.69
BUSDT, about 2.81M ORN at the oracle price, against at most ~1.96M ORN of collateral) fails
`checkPosition(alice)`. `redeemAtomic` reverts with `IncorrectPosition()`, the flash loan unwinds,
and no ORN, BNB, XRP or BUSDT leaves the vault.

**Provenance.** Derived. No post-mortem or fix commit was found (Orion's public `orion-exchange`
repository ends in 2021). After the incident the proxy `0xe9d1…17Ca` was pointed at a new
implementation, `0x3677ff2d89ea10ba5200e6bb3a37106ae33db0ad`, which is not verified on BscScan;
its bytecode no longer contains the `lockStake`, `requestReleaseStake` or `lockAtomic` selectors, so
Orion appears to have removed staking rather than repaired it. Removing the function would also
break the PoC's setup, so this patch keeps it and adds the liability bookkeeping the protocol already
uses for deposits. It does not implement the doc-comment rule "unlock is impossible if user has
liabilities", which is a stricter policy and not needed to remove the cause. `checkPosition` is
not bypassed through an empty `liabilities[]` array — on-chain storage
shows alice's array length going 1 → 2 → 3, and the PoC's control test reads 3 entries after the
setup. Negative balances on the redeem path are allowed by the margin design and are what
`checkPosition` is for; the drain comes from the duplicate entries inflating that check.

**Verified with Foundry.** Patched source:
[patch/src/contracts/OrionVault.sol](patch/src/contracts/OrionVault.sol); test:
[test/Tradeonorion_patch.sol](test/Tradeonorion_patch.sol).

```bash
_shared/run_poc.sh 2024-05-Tradeonorion_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsVault` (control, original code) | PASS: alice has 3 ORN liability entries for a -0.1 ORN balance; 498,921.93 ORN, 79.90 BNB, 62,444.73 XRP drained, 17,844.69 BUSDT kept |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: alice has 1 ORN entry; the flash loan reverts with `IncorrectPosition()`; the vault keeps all its ORN/BUSDT/XRP/BNB (plus alice's own 0.3 ORN and 1 BUSDT deposits) |
| `test_patched_releaseStakeRepaysLiability` (functionality) | PASS: a user whose stake repays a -0.1 ORN debt ends with balance 0, no liability, a positive position, and withdraws his 1 BUSDT |
| `test_patched_stakeReleaseWithdraw` (functionality) | PASS: deposit 5 ORN, stake 3, release, withdraw 5 ORN — unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the `checkPosition(order.sender)`
line of `redeemAtomic`, where the first drain order now reverts.

## How to reproduce

```bash
_shared/run_poc.sh 2024-05-Tradeonorion_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 39,104,878). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; the
  default public endpoint (`bnb.api.onfinality.io`) rate-limits (HTTP 429) and must be swapped
  out.
- Result: `[PASS] testExploit()`.

Expected tail:

```
  [End] Attacker ORN balance after exploit: 498921.92920826
  [End] Attacker BNB balance after exploit: 79228162594.160497333543950335
  [End] Attacker XRP balance after exploit: 62444.730331000000000000
  [End] Attacker BUSDT balance after exploit: 17844.686077960000000000

Ran 1 test for test/Tradeonorion_exp.sol:ContractTest
[PASS] testExploit() (gas: 2324156)
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

(The BNB "balance" shown is the Foundry test EOA's pre-funded balance plus the 79.896 BNB drained;
the delta over the `[Begin]` line is the stolen ~79.90 BNB.)

---

*Reference: MetaSec_xyz disclosure — https://x.com/MetaSec_xyz/status/1796008961302258001 (Orion Protocol / "Trade On Orion", BSC, ~$645K).*
