# Allbridge Core Exploit — `withdraw()` Took Equal Amounts From Both Sides and Left a Pool With an Extreme Price

> **Vulnerability classes:** vuln/logic/incorrect-accounting · vuln/defi/price-manipulation · vuln/defi/slippage

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that fail the whole-project build, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/Pool_179aaD/Pool.sol](sources/Pool_179aaD/Pool.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About **$572,700** from the BUSD and USDT pools. In this PoC run the attacker keeps **549,889.57 BUSD** after the flash-loan fee and swap costs |
| **Vulnerable contract** | `Pool` (Allbridge Core StableSwap) — BUSD pool [`0x179aaD597399B9ae078acFE2B746C09117799ca0`](https://bscscan.com/address/0x179aaD597399B9ae078acFE2B746C09117799ca0#code) |
| **Second pool drained** | USDT pool [`0xB19Cd6AB3890f18B662904fd7a40C003703d2554`](https://bscscan.com/address/0xB19Cd6AB3890f18B662904fd7a40C003703d2554#code) |
| **Router / Bridge** | `Bridge` [`0x7E6c2522fEE4E74A0182B9C6159048361BC3260A`](https://bscscan.com/address/0x7E6c2522fEE4E74A0182B9C6159048361BC3260A#code) |
| **Flash-loan source** | PancakeSwap BUSD/USDT pair `0x7EFaEf62fDdCCa950418312c6C91Aef321375A00` |
| **Attacker tx (referenced in PoC)** | `0x7ff1364c3b3b296b411965339ed956da5d17058f3164425ce800d64f1aef8210` |
| **Chain / fork block / date** | BSC / 26,982,067 / April 1, 2023 |
| **Compiler** | Solidity v0.8.9 (`+commit.e5eed63a`), optimizer 200 runs |
| **Bug class** | `withdraw()` subtracts equal amounts from both sides of a lopsided pool and leaves an extreme price; the next bridge swap uses it |

---

## TL;DR

Allbridge Core swapped stablecoins through pools. Each pool has two numbers: `tokenBalance`, the real stablecoins, and `vUsdBalance`, a
virtual dollar balance that exists only in the books. If the two are about equal, one token costs about one virtual dollar. If there are
far fewer real tokens than virtual dollars, the token becomes extremely expensive.

The weak point is `withdraw()`. It subtracts **the same amount from both numbers**. That is harmless in a balanced pool. But if one side
is a little smaller, a large withdrawal can bring this side almost to zero while the other side still has a lot.

1. The attacker borrows 7,500,000 BUSD and deposits 5,000,000 of it into the BUSD pool. They now own about 94% of it.
2. They swap 495,784 USDT for BUSD through the bridge. The BUSD pool is now slightly lopsided: 4.83 million real, 5.80 million virtual.
3. They withdraw almost all of their deposit. The pool subtracts 4,830,999 from both sides, and **43.73 real BUSD against 968,132 virtual
   dollars** are left ([output.txt:273-277](output.txt)).
4. They swap 40,000 BUSD through the bridge. The BUSD pool gives **789,394 virtual dollars** for it, and the
   USDT pool pays these out as **789,647 USDT** ([output.txt:313](output.txt)).
5. They withdraw the rest, repay the flash loan and keep **549,890 BUSD** ([output.txt:432](output.txt)).

The withdrawal itself is not where the attacker earns: it pays back about what the deposit cost. The profit comes from step 4, at the
wrong price that the withdrawal left behind.

---

## Background — what Allbridge Core's Pool does

There is one `Pool` for each stablecoin. Amounts inside a pool have 3 decimals, so `5,322,629,245` means 5,322,629.245 BUSD.

- `tokenBalance`: the stablecoins in the pool.
- `vUsdBalance`: virtual dollars. They have no token behind them. They are the unit in which pools pay each other.
- `d`: the size of the pool on the StableSwap curve (the formula from Curve). Deposits and withdrawals change it.

A swap from USDT to BUSD goes through both pools: the USDT pool takes the tokens and gives virtual dollars, and the BUSD pool takes the virtual dollars
and gives BUSD. Users call [`Bridge.swap()`](sources/Bridge_7E6c25/Bridge.sol#L2630-L2638) for this. Deposits and withdrawals go directly to
the pool. Everyone can use both.

---

## The vulnerable code

### 1. `withdraw()` subtracts the same amount from both sides

```solidity
uint256 amountSP = _preWithdrawSwap(
    tokenBalance * amountLp / totalLpAmount_,
    vUsdBalance * amountLp / totalLpAmount_
);

// Always equal amounts removed from actual and virtual tokens
tokenBalance -= amountSP;     // ⚠️ 4,831,042 − 4,830,999 = almost nothing
vUsdBalance -= amountSP;      // ⚠️ 5,799,131 − 4,830,999 = 968,132
```
([Pool.sol:2519-2538](sources/Pool_179aaD/Pool.sol#L2519-L2538))

`_preWithdrawSwap()` calculates a fair amount: it takes the user's share of both sides and changes the virtual part into real tokens at the curve price
([Pool.sol:2542-2564](sources/Pool_179aaD/Pool.sol#L2542-L2564)). But nothing checks **what is left** in the pool.

### 2. The next swap uses the price of the pool that is left

```solidity
tokenBalance += amountIn;                              // 43.73 + 39,940 BUSD
uint256 vUsdNewAmount = this.getY(tokenBalance);       // the curve: only 178,739 virtual dollars are needed now
if (vUsdBalance > vUsdNewAmount) {
    result = vUsdBalance - vUsdNewAmount;              // ⚠️ 789,394 virtual dollars for 40,000 BUSD
}
```
([Pool.sol:2567-2588](sources/Pool_179aaD/Pool.sol#L2567-L2588))

The other pool accepts virtual dollars from the bridge at its own, normal price. It can't know that they were so cheap.

---

## Root cause — why it was possible

A withdrawal should make the pool **smaller, but not change its price**. For that, it has to take the same *percentage* from both sides. Allbridge's
`withdraw()` took the same *amount*.

The size `d` shows the damage. Before the withdrawal, each LP unit stood for about 2.0 units of `d`. After it, only for 0.45:

| BUSD pool | Before `withdraw()` | After `withdraw()` | Change |
|---|---:|---:|---:|
| `tokenBalance` | 4,831,042,788 | **43,730** | −99.999% |
| `vUsdBalance` | 5,799,131,323 | 968,132,265 | −83.3% |
| LP units | 5,311,045,087 | 480,782,471 | −90.9% |
| `d` | 10,629,090,279 | 216,968,369 | −98.0% |

([output.txt:273-278](output.txt))

The remaining LP units belong to the other users and, in small part, to the attacker. Their value was not paid out to anyone in this step. It
stayed in the pool as a wrong price, and the first person to swap could take it. In the same transaction, this was the attacker.

There was also no limit for how lopsided a pool may become. The fix below adds one.

---

## Preconditions

- **A large part of the pool's LP.** The attacker deposits 5,000,000 BUSD into a pool that had 322,629 BUSD in its books.
- **A lopsided pool.** One swap through the bridge is enough, and the attacker gets nearly equal value back for it.
- **Money for one transaction.** A PancakeSwap flash loan of 7,500,000 BUSD, fee 22,500 BUSD.
- **No waiting time** between deposit, swap and withdrawal.

---

## Attack walkthrough (with on-chain numbers from the trace)

The balances are those of the BUSD pool, in units with 3 decimals.

| # | Step | `tokenBalance` | `vUsdBalance` | Trace |
|---|---|---:|---:|---|
| 1 | Change 2,003,300 BUSD into USDT in another pool, then deposit 5,000,000 BUSD | 5,322,629,245 | 5,306,461,333 | [:61-127](output.txt) |
| 2 | Change 496,700 BUSD into USDT, then deposit 2,000,000 USDT into the USDT pool | same | same | [:129-194](output.txt) |
| 3 | Bridge: 495,784.26 USDT → 490,849.07 BUSD | 4,831,042,788 | 5,799,131,323 | [:210-240](output.txt) |
| 4 | Withdraw 4,830,262,616 LP → 4,830,999.06 BUSD + 554.99 rewards | **43,730** | 968,132,265 | [:255-278](output.txt) |
| 5 | Bridge: 40,000 BUSD → **789,647.46 USDT** | 39,983,730 | 178,738,726 | [:291-322](output.txt) |
| 6 | Withdraw 1,993,728,530 LP from the USDT pool → 1,995,192.85 USDT + 1,237.66 rewards | same | same | [:336-359](output.txt) |
| 7 | Change all USDT into 2,789,986.45 BUSD and repay 7,522,500 | same | same | [:363-432](output.txt) |

### Where the profit comes from

| Item | About, in USD |
|---|---:|
| Step 5: 789,647 received for 40,000 | +749,647 |
| LP units that the attacker left in both pools | −169,600 |
| Flash-loan fee | −22,500 |
| Step 3: cost of the first bridge swap | −4,900 |
| Deposits and withdrawals, compared with their cost | −2,500 |
| Swaps in the other pool | −300 |
| **Profit** | **≈ 549,890** |

The two withdrawals together cost the attacker a little money. The BUSD pool went from 325,707.53 to 43,304.41 BUSD, and the USDT pool from
488,514.69 to 198,220.99 USDT.


---

## Diagrams

```mermaid
flowchart TD
    A["Deposit 5,000,000 BUSD<br/>real 5,322,629 / virtual 5,306,461"] --> B["Swap 495,784 USDT for BUSD<br/>real 4,831,042 / virtual 5,799,131"]
    B --> C["Withdraw: minus 4,830,999 on BOTH sides<br/>real 43.73 / virtual 968,132"]
    C --> D["Swap 40,000 BUSD<br/>the pool gives 789,394 virtual dollars"]
    D --> E["The USDT pool pays<br/>789,647 USDT"]

    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style D fill:#fff3e0,stroke:#ef6c00
    style E fill:#ffcdd2,stroke:#c62828
```

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant B as Bridge
    participant P as BUSD pool
    participant U as USDT pool

    A->>P: deposit 5,000,000 BUSD
    A->>U: deposit 2,000,000 USDT
    A->>B: swap 495,784 USDT for BUSD
    B->>U: take USDT, give 492,670 virtual dollars
    B->>P: take virtual dollars, pay 490,849 BUSD
    A->>P: withdraw 4,830,262,616 LP
    P-->>A: 4,830,999 BUSD
    Note over P: real 43.73, virtual 968,132
    A->>B: swap 40,000 BUSD for USDT
    B->>P: take BUSD, give 789,394 virtual dollars
    B->>U: take virtual dollars
    U-->>A: 789,647 USDT
    A->>U: withdraw 1,993,728,530 LP
    Note over A: repay 7,522,500 BUSD
```

---

## Why each magic number

- **5,000,000 BUSD deposit:** makes the attacker the owner of about 94% of the BUSD pool, so one withdrawal can take almost everything.
- **495,784 USDT swap:** this is all the USDT the attacker has left. It makes the real side the smaller one.
- **4,830,262,616 LP:** chosen so that the withdrawal takes 4,830,999 BUSD out of 4,831,042. Only 43.73 BUSD are left. The attacker leaves
  166 million LP units behind, because a larger withdrawal would need more real BUSD than the pool has.
- **40,000 BUSD:** a small payment into a pool with 43.73 BUSD, but enough to get most of the 968,132 virtual dollars.
- **1,993,728,530 LP:** takes the second deposit out of the USDT pool again.

---

## Remediation

1. **Withdraw the same percentage from both sides.** Then a withdrawal doesn't change the price. Allbridge did this in its new version.
2. **Limit how lopsided a pool can become.** This is the fix below. Allbridge added the same check to its swaps.
3. **Check the state after a withdrawal**, not only the amount that is paid out. The value per LP unit for the users who stay must not fall.
4. **Add a waiting time** between a deposit and its withdrawal. The attack needs both in one transaction.

---

## Fix

**Reject any withdraw or swap that leaves the pool's real and virtual balances more than 20:1 apart.**
The BUSD `Pool` gets the `validateBalanceRatio` modifier of the relaunched Allbridge Core `Pool`:
after `withdraw()`, `swapToVUsd()` or `swapFromVUsd()` has run, the smaller of `tokenBalance` and
`vUsdBalance` must still be at least 500 BP (5%) of the larger, or the call reverts. The function
bodies, the storage layout and the external interface are unchanged; the threshold is a constant.

```diff
     // Subtract X and Y for that amount, calculate current price and withdraw the token to the user according to the price
-    function withdraw(uint256 amountLp) external {
+    function withdraw(uint256 amountLp) external validateBalanceRatio {
         uint256 totalLpAmount_ = totalLpAmount; // Gas optimization
 
     // Transfer amount from the user to the bridge, calculate new Y according to new X, and return the difference between old and new value
-    function swapToVUsd(address user, uint256 amount) external onlyRouter returns (uint256) {
+    function swapToVUsd(address user, uint256 amount) external onlyRouter validateBalanceRatio returns (uint256) {
 
     // Calculate new X according to new Y, Transfer calculated amount from the bridge to the user, and return the amount
-    function swapFromVUsd(address user, uint256 amount) external onlyRouter returns (uint256) {
+    function swapFromVUsd(address user, uint256 amount) external onlyRouter validateBalanceRatio returns (uint256) {
 
     function setRouter(address _router) external onlyOwner {
         router = _router;
     }
+
+    // Balance-ratio guard from the relaunched Allbridge Core Pool: no withdraw or swap may
+    // leave the real and the virtual balance further apart than BALANCE_RATIO_MIN_BP (5%).
+    uint256 private constant BALANCE_RATIO_MIN_BP = 500;
+
+    modifier validateBalanceRatio() {
+        _;
+        if (tokenBalance > vUsdBalance) {
+            require(vUsdBalance * BP / tokenBalance >= BALANCE_RATIO_MIN_BP, "Pool: low vUSD balance");
+        } else if (tokenBalance < vUsdBalance) {
+            require(tokenBalance * BP / vUsdBalance >= BALANCE_RATIO_MIN_BP, "Pool: low token balance");
+        }
+    }
 }
```

**Why it stops the exploit.** The profit comes from the state `withdraw()` leaves behind: after the
symmetric burn the BUSD pool holds 43,730 real units against 968,132,265 vUSD units, so the
attacker's next 40,000 BUSD swap buys 789,394 vUSD, which the USDT pool pays out as ~789,647 USDT.
The bridge swap before the withdraw still passes the guard (4,831,042,788 against 5,799,131,323,
about 83%). The withdraw does not: 43,730 / 968,132,265 is about 0.45 BP, below the 500 BP minimum,
so it reverts with `Pool: low token balance`. The revert unwinds the whole flash-loan transaction:
the attacker ends with 0 BUSD and both pools keep every token.

**Provenance.** Allbridge paused Core after the attack and relaunched it in May 2023 with a reworked
`Pool` ([`Pool.sol` at the pre-release commit, 2023-05-12](https://github.com/allbridge-io/allbridge-core-evm-contracts/blob/13bfc0fe7a9c69e1a8c45ebca97b6f59685d69d4/contracts/Pool.sol#L84-L94)).
That `Pool` adds `validateBalanceRatio` on `swapToVUsd()`/`swapFromVUsd()` with a settable
`balanceRatioMinBP` (Allbridge's `scripts/pool/set-balance-ratio-min-bp.ts` sets 500), and it
replaces the `_preWithdrawSwap` withdraw with a proportional one paid out of a new `reserves`
ledger. The guard here is that modifier verbatim, with three deviations: the threshold is a
500 BP constant (an etched runtime cannot run a constructor or setter); it is also applied to
`withdraw()`, the call that pushes the balances apart in this attack; and the proportional
withdraw is left out, because it needs the new `reserves` storage and different LP units. Only the
BUSD pool is patched. The USDT pool (`0xB19C…2554`) has the same bug in a slightly different
verified `Pool.sol` and would need the same change; the attack reverts in the BUSD pool before it
reaches the USDT pool's `withdraw()`. The relaunched withdraw removes amounts
proportional to each balance, which leaves the curve price unchanged.

**Verified with Foundry.** The patched source ([patch/src/Pool.sol](patch/src/Pool.sol)) is compiled
with the on-chain contract's exact compiler settings (solc 0.8.9, optimizer 200 runs) and etched
over the live BUSD `Pool` at the fork block
([patch/runtime/](patch/runtime/0x179aad597399b9ae078acfe2b746c09117799ca0.hex)).
[test/Allbridge_exp2_patch.sol](test/Allbridge_exp2_patch.sol) runs the same `AllbridgeDrain`
attack against both versions:

```bash
_shared/run_poc.sh 2023-04-Allbridge_exp2 -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPools` (control, original code) | PASS: attacker keeps 549,874.39 BUSD; the BUSD pool loses 282,403.12 BUSD and the USDT pool 290,278.55 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Pool: low token balance`; attacker 0 BUSD, pools keep 325,707.53 BUSD and 488,514.69 USDT, `tokenBalance`/`vUsdBalance` unchanged |
| `test_patched_depositSwapWithdrawStillWork` (functionality) | PASS: a 100,000 BUSD deposit, a 10,000 USDT → 9,978.76 BUSD bridge swap and a full withdraw (100,003.42 BUSD back) all pass the guard |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `Pool`. "Go to the fix" jumps to the `require` in
`validateBalanceRatio` that reverts at the end of the attacker's `withdraw()`.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
PoCs that fail the whole-project `forge build`):

```bash
_shared/run_poc.sh 2023-04-Allbridge_exp2 -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 26,982,067 is old; most public BSC RPCs prune
  that state and fail with `header not found` / `missing trie node`).
- Result: `[PASS] testExploit()` with the attacker's final BUSD balance logged.

Expected tail:

```
Ran 1 test for test/Allbridge_exp2.sol:ContractTest
[PASS] testExploit() (gas: 912743)
Logs:
  BUSDPool tokenBalance, BUSDPool vUsdBalance, BUSD/vUSD rate: 5322629245 5306461333 1
  BUSDPool tokenBalance, BUSDPool vUsdBalance, vUSD/BUSD rate: 4831042788 5799131323 1
  BUSDPool tokenBalance, BUSDPool vUsdBalance, vUSD/BUSD rate: 43730 968132265 22138
  BUSDPool tokenBalance, BUSDPool vUsdBalance, vUSD/BUSD rate: 39983730 178738726 4
  Attacker BUSD balance after exploit: 549889.574365192879687841

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: PeckShield / Beosin / @gbaleeeee threads linked in the PoC header; SlowMist Hacked
database (Allbridge, BSC, April 2023, ~$573K).*
