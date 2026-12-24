# AI SPACE (AIS) Exploit — A Transfer of 0 Tokens Erased the Burn, So Rewards Were Free

> **Vulnerability classes:** vuln/logic/state-update · vuln/access-control/missing-modifier · vuln/logic/reward-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated PoCs that do not
> compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/AISPACE_6844Ef/AISPACE.sol](sources/AISPACE_6844Ef/AISPACE.sol).
> PoC: [test/AIS_exp.sol](test/AIS_exp.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$60.7k** — **60,686.88 USDT** extracted from the AIS/USDT PancakeSwap-V2 pair |
| **Vulnerable contract** | `AISPACE` (AIS token) — [`0x6844Ef18012A383c14E9a76a93602616EE9d6132`](https://bscscan.com/address/0x6844Ef18012A383c14E9a76a93602616EE9d6132#code) |
| **Secondary vulnerable contract** | "MarketVault" — [`0xFFAc2Ed69D61CF4a92347dCd394D36E32443D9d7`](https://bscscan.com/address/0xFFAc2Ed69D61CF4a92347dCd394D36E32443D9d7) (unverified; has a permissionless `setAdmin` + `transferToken`) |
| **Victim pool** | AIS/USDT PancakeSwap-V2 pair — `0x1219F2699893BD05FE03559aA78e0923559CF0cf` |
| **Flash-loan source** | PancakeSwap-V3 USDT pool — `0x4f31Fa980a675570939B737Ebdde0471a4Be40Eb` |
| **Attacker EOA** | `0x84f37F6cC75cCde5fE9bA99093824A11CfDc329D` (frontrun by `0x7cb74265e3e2d2b707122bf45aea66137c6c8891`) |
| **Attacker contract** | `0xf6f60b0e83d9837c1f247c575c8583b1d085d351` (frontrunner: `0x15ffd1d02b3918c9e56f75e30d23786d3ef2b5bc`) |
| **Attack tx** | [`0x0be817b6a522a111e06293435c233dab6576d7437d0e148b45efcf7ab8a10de0`](https://bscscan.com/tx/0x0be817b6a522a111e06293435c233dab6576d7437d0e148b45efcf7ab8a10de0) |
| **Chain / block / date** | BSC / 33,916,687 (PoC fork) / Nov 2023 |
| **Compiler** | Solidity v0.8.20, optimizer **200 runs** |
| **Bug class** | The planned burn (`PendingBrun`) is **overwritten** by the next transfer instead of added up, while the planned reward adds up correctly. `setSwapPairs()` and the vault's `setAdmin()` are also open to everyone |

---

## TL;DR

When AIS is traded in a pool, two things should happen later: some of the trader's tokens are **burned**, and some new tokens are **created** as a market
reward. The burn is larger than the reward, so trading makes the supply smaller.

The token writes both amounts down at each trade. The rewards are added up: `PendingMint += …`. But the burn is written with `PendingBrun = …`. So
the next transfer **replaces** the old burn. A transfer of **0 tokens** replaces it with 0.

1. The attacker borrows 3,000,000 USDT and buys 142,406 AIS.
2. They send 128,165 AIS to the pool. The token notes a burn of 12,816 AIS and a reward of 10,253 AIS ([output.txt:113-118](output.txt)).
3. They send 0 AIS. The burn is now 0; the reward stays ([output.txt:123-128](output.txt)).
4. They call `skim()` on the pool, which returns the 128,165 AIS. This notes another reward of 5,126 AIS. A second `skim()` erases the burn again
   ([output.txt:138-164](output.txt)).
5. They repeat this 100 times. No tokens are lost, but the reward has grown to **1,543,728 AIS**, more than ten times what they bought.
6. They create this reward with `harvestMarket()`. It goes to a vault that lets anyone become its admin, so the attacker takes 90% of it.
7. They sell 1,531,763 AIS for 3,062,187 USDT, repay the loan and keep **60,686.88 USDT** ([output.txt:6008](output.txt)).

---

## Background — what AISPACE does

The token has a few unusual parts:

| Name in the code | Meaning |
|---|---|
| `Pairs[address]` | Addresses that count as a trading pool |
| `PendingBrun[account]` | Tokens of this account that will be burned at its next normal transfer. (The name has a typing error; it means "burn") |
| `PendingMint` | All rewards so far |
| `MintPosition` | The rewards that have already been created |
| `harvestMarket()` | Creates the rewards that are still missing and sends them to the vault. Anyone can call it |

`balanceOf()` shows the balance **minus** the planned burn. So an account can't use tokens that will be burned. That is the protection which the bug switches off.

The pool had 68,743 USDT and 145,677 AIS before the attack ([output.txt:63](output.txt)).

---

## The vulnerable code

### 1. The burn is overwritten, the reward is added up

```solidity
if (Pairs[from]){                                   // tokens leave a pool
    _transfer(from, to, value);
    PendingBrun[to] = value*5/100;                  // ⚠️ "=": the old amount is lost
    PendingMint += value*4/100;                     // "+=": correct
    ...
}
if (Pairs[to]){                                     // tokens go to a pool
    require(balanceOf(from)>value*111/100,"insufficient funds for burn!");
    _transfer(from, to, value);
    PendingBrun[from] = value*10/100;               // ⚠️ "=" again
    PendingMint += value*8/100;
    ...
}
```
([AISPACE.sol:973-988](sources/AISPACE_6844Ef/AISPACE.sol#L973-L988))

With `value = 0`, the two lines with ⚠️ write 0.

### 2. Everyone can add a "pool"

```solidity
function setSwapPairs(address _address) public { //onlyOwner {
    Pairs[_address] = true;
}
```
([AISPACE.sol:949-951](sources/AISPACE_6844Ef/AISPACE.sol#L949-L951))

The protection was there once, but only as a comment. An address that counts as a pool isn't checked for its planned burn when it sends tokens. The attacker used
this at the end, to sell everything at once ([output.txt:5930](output.txt)).

### 3. Everyone can become admin of the vault

The vault `0xFFAc2Ed…` receives the rewards. Its source code isn't published, but the trace shows that `setAdmin()` accepts a call from anyone
([output.txt:5916-5918](output.txt)).

---

## Root cause — why it was possible

The project had a sound rule: *each trade burns more than it creates.*

| Trade of 100 AIS | Planned burn | Planned reward |
|---|---:|---:|
| To the pool (sale) | 10 | 8 |
| From the pool (purchase) | 5 | 4 |

This rule holds only if both sides are really counted. With `=`, only the **last** burn is counted, and the attacker makes the last one zero:

| One round of the attack | Burn noted | Reward in total |
|---|---:|---:|
| Send 128,165 AIS to the pool | 12,816 | +10,253 |
| Send 0 AIS to the pool | **0** | +0 |
| `skim()`: 128,165 AIS come back | 6,408 | +5,126 |
| `skim()` again: 0 AIS come back | **0** | +0 |
| **After the round** | **0** | **+15,380** |

**Which part mattered most?** We tested the attack on a copy of the chain:

- *Without the open `setSwapPairs()`*, it still works and takes 59,902 USDT. The attacker then has to leave a small part of their tokens unsold.
- *With a burn that adds up*, 100 rounds would create 113,970 AIS and burn 142,406 AIS of the attacker's own tokens. They would lose money.

So the overwritten burn is the main cause. The open `setAdmin()` of the vault was also necessary in this form of the attack, because the rewards go
there.

`skim()` itself isn't the error. It returns what was sent to the pool above its records, as in every Uniswap V2 pool.

---

## Preconditions

- Transfers of 0 tokens are allowed.
- `harvestMarket()` is open to everyone.
- The vault gives its tokens to anyone who makes themselves admin.
- A large amount of AIS for a moment. Rewards depend on the amount that is moved, so the attacker first buys 98% of the pool's AIS with a flash loan.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Trace | Result |
|---|---|---|---|
| 1 | Flash loan | [:37-49](output.txt) | 3,000,000 USDT, fee 1,500 |
| 2 | Buy AIS | [:52-83](output.txt) | 142,406.16 AIS; planned burn 7,120 AIS |
| 3 | `skim()` with nothing to collect | [:93-106](output.txt) | Planned burn 0 |
| 4 | 100 rounds, see the table above | [:111-5906](output.txt) | Reward +15,380 AIS per round |
| 5 | `harvestMarket()` | [:5909-5914](output.txt) | 1,543,728.29 new AIS in the vault |
| 6 | `setAdmin()` and `transferToken()` | [:5916-5924](output.txt) | 1,389,357.51 AIS for the attacker |
| 7 | `setSwapPairs()` with their own address | [:5930](output.txt) | They can send their whole balance |
| 8 | Sell | [:5936-5979](output.txt) | 1,531,763.68 AIS → 3,062,186.88 USDT |
| 9 | Repay | [:5986](output.txt) | 3,001,500 USDT |

### Profit accounting (USDT)

| Item | USDT |
|---|---:|
| Flash loan | +3,000,000.00 |
| Purchase of AIS | −3,000,000.00 |
| Sale of AIS | +3,062,186.88 |
| Repayment with fee | −3,001,500.00 |
| **Profit** | **60,686.88** |

The pool had 68,743.06 USDT before and 6,556.17 USDT afterwards.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant T as AIS token
    participant P as AIS/USDT pool
    participant V as Reward vault

    A->>P: buy 142,406 AIS for 3,000,000 USDT
    loop 100 rounds
        A->>T: send 128,165 AIS to the pool
        Note over T: burn = 12,816, reward +10,253
        A->>T: send 0 AIS to the pool
        Note over T: burn = 0
        A->>P: skim()
        P-->>A: 128,165 AIS back
        Note over T: burn = 6,408, reward +5,126
        A->>P: skim() again, 0 AIS
        Note over T: burn = 0
    end
    A->>T: harvestMarket()
    T->>V: 1,543,728 new AIS
    A->>V: setAdmin(attacker), transferToken()
    V-->>A: 1,389,357 AIS
    A->>P: sell 1,531,763 AIS
    P-->>A: 3,062,187 USDT
```

### Two counters, one wrong sign

```mermaid
flowchart TD
    T["Trade with the pool"] --> B["Planned burn"]
    T --> M["Planned reward"]
    B --> BE["PendingBrun = new amount<br/>(replaces the old one)"]
    M --> ME["PendingMint += new amount<br/>(adds up)"]
    BE --> Z["A transfer of 0 sets the burn to 0"]
    ME --> K["The reward stays"]
    Z --> F(["Free new tokens in each round"])
    K --> F

    style BE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Z fill:#fff3e0,stroke:#ef6c00
    style ME fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **3,000,000 USDT:** buys almost all AIS in the pool. A larger amount per round means more reward per round.
- **90% per round:** a sale needs 111% of the amount as balance, to leave room for the burn. 90% fits.
- **100 rounds:** 100 × 15,380 = 1,537,987 AIS. The first purchase and older rewards add the rest.
- **90% of the vault:** the attacker leaves the other 10% there. The pool was almost empty anyway.

---

## Remediation

1. **Add planned amounts up.** `PendingBrun` needs `+=`, like `PendingMint`. This is the main part of the fix below.
2. **Protect `setSwapPairs()` again** with `onlyOwner`. This is the second part of the fix.
3. **Protect the vault.** `setAdmin()` must accept calls only from the current admin.
4. **Burn and reward at the same time.** If both happen in the same transfer, there are no notes that can be erased.
5. **Test this rule:** after any number of trades, all burns together are at least as large as all rewards.

---

## Fix

**Add pending burns up instead of overwriting them, and make setSwapPairs owner-only again.**
Three lines of `AISPACE` change: `_transferAIS()` adds each pair transfer's burn to `PendingBrun`
(`+=` instead of `=`), and `setSwapPairs()` gets back the `onlyOwner` that was commented out.
No storage layout change, no interface change.

```diff
     uint public MintPosition;
-    function setSwapPairs(address _address) public { //onlyOwner {
+    function setSwapPairs(address _address) public onlyOwner {
         Pairs[_address] = true;
     }
@@
     function _transferAIS(address from, address to, uint256 value) private  returns (bool)  {
         if (Pairs[from]){
             _transfer(from, to, value);
-            PendingBrun[to] = value*5/100;
+            PendingBrun[to] += value*5/100;
             PendingMint += value*4/100;
             IMarketVault(MarketAddress).addMarketValue(value*4/100);
             return true;
@@
         if (Pairs[to]){
             require(balanceOf(from)>value*111/100,"insufficient funds for burn!"); 
             _transfer(from, to, value);
-            PendingBrun[from] = value*10/100;
+            PendingBrun[from] += value*10/100;
             PendingMint += value*8/100;
             IMarketVault(MarketAddress).addMarketValue(value*8/100);
             return true;
```

**Why it stops the exploit.** Every pair transfer is meant to cost a burn (10% on a sell, 5% on a
buy) that is larger than the `PendingMint` it accrues (8% / 4%). On the original code that burn is
assigned with `=`, so any later pair transfer overwrites it. The PoC's `transfer(pair, 0)` and the
pair's second, zero-value `skim()` reset it to 0 every round, so the 100-round skim loop accrues
`PendingMint` for free and `harvestMarket()` mints 1,543,728 AIS into the vault the attacker then
seizes. With `+=`, the burns add up: the attacker's usable balance (`balanceOf` minus
`PendingBrun`) shrinks every round, the loop leaves 142,406 AIS of its own tokens pending burn and
`harvestMarket()` mints only 113,970 AIS. Even after taking 90% of the vault (102,575 AIS), the
attacker holds less AIS than the 135,285 it bought. `onlyOwner` closes the other path: an address
flagged as a pair transfers through the `Pairs[from]` branch, which checks no balance and can spend
tokens under a pending burn. In the replayed attack, `setSwapPairs(self)` reverts with
`OwnableUnauthorizedAccount`, the flash loan unwinds, and the AIS/USDT pair keeps its 68,743 USDT
(the original run takes 62,187 USDT from it).

**Provenance.** Derived: no post-mortem, fix commit or patched redeploy of AISPACE was found. The
[Phalcon alert](https://twitter.com/Phalcon_xyz/status/1729861048004391306) only links the attack
transaction. Restoring `onlyOwner` (Remediation item 2) is not enough on its own: on the original
code the attack works without `setSwapPairs` by selling only what the 111% check allows, and still
takes 59,902 USDT (`test_vulnerable_variantWithoutSetSwapPairsStillProfits`). The MarketVault's open `setAdmin()` is part of the attack
too, but that contract is unverified and is not patched.

**Verified with Foundry.** The patched source ([patch/src/AISPACE.sol](patch/src/AISPACE.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live AIS token at
the fork block ([patch/runtime/](patch/runtime/0x6844ef18012a383c14e9a76a93602616ee9d6132.hex)).
[test/AIS_patch.sol](test/AIS_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-11-AIS_exp --match-path test/AIS_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker profit 60,686.88 USDT; pair USDT 68,743.06 → 6,556.17 |
| `test_vulnerable_variantWithoutSetSwapPairsStillProfits` (control, original code) | PASS: without `setSwapPairs`, profit 59,902.03 USDT |
| `test_vulnerable_pumpMintsUnbackedAIS` (control, original code) | PASS: 142,406 AIS bought, 1,543,728 AIS minted, attacker ends with 1,531,764 AIS |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `OwnableUnauthorizedAccount`; pair keeps 68,743.06 USDT, no AIS minted |
| `test_patched_variantWithoutSetSwapPairsBlocked` (attack without `setSwapPairs`) | PASS: the flash-loan repayment reverts ("BEP20: transfer amount exceeds balance"); pair keeps its USDT |
| `test_patched_pumpMintIsBackedByBurn` (pump on patched code) | PASS: 113,970 AIS minted against 142,406 AIS pending burn; attacker ends with 102,575 AIS of the 135,285 it bought |
| `test_patched_buySellTransferAndOwnerSetSwapPairs` (functionality) | PASS: router buy and sell work, pending burns add up, a normal transfer burns them; only the owner can register a pair |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" lands on the `onlyOwner` that rejects
`setSwapPairs(self)`; the walkthrough shows the burns adding up in the skim loop first.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a single `forge build`):

```bash
_shared/run_poc.sh 2023-11-AIS_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 33,916,687). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block. Public BSC
  RPCs that prune old state fail with `header not found` / `missing trie node`; if blastapi returns a
  transient `history index only covers up to …` pipeline-sync error, simply re-run.
- Result: `[PASS] testExploit()` with `USDT profit: 60686.884783691370295991`.

Expected tail:

```
Ran 1 test for test/AIS_exp.sol:AISExploit
[PASS] testExploit() (gas: 7954032)
Logs:
  USDT profit: 60686.884783691370295991

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: Phalcon analysis — https://twitter.com/Phalcon_xyz/status/1729861048004391306 ;
SlowMist Hacked — https://hacked.slowmist.io/ (AIS, BSC, ~$61K).*
