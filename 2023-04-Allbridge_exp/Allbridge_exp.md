# Allbridge Exploit — A Withdrawal Left the Pool Lopsided, and 40,000 BUSD Then Bought 789,632 BSC-USD

> **Vulnerability classes:** vuln/logic/incorrect-accounting · vuln/defi/price-manipulation · vuln/defi/slippage

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Pool.sol](sources/Pool_B19Cd6/Pool.sol),
> [Bridge.sol](sources/Bridge_7E6c25/Bridge.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About **$572,700** from two pools (282,403 BUSD and 290,279 BSC-USD). The attacker kept **549,874.39 BUSD** after the flash-loan fee and swap costs |
| **Vulnerable contract** | Allbridge `Pool` (StableSwap) — BUSD pool [`0x179aaD597399B9ae078acFE2B746C09117799ca0`](https://bscscan.com/address/0x179aaD597399B9ae078acFE2B746C09117799ca0#code) and BSC-USD pool [`0xB19Cd6AB3890f18B662904fd7a40C003703d2554`](https://bscscan.com/address/0xB19Cd6AB3890f18B662904fd7a40C003703d2554#code) |
| **Router / entry** | Allbridge `Bridge` (acts as Router) — [`0x7E6c2522fEE4E74A0182B9C6159048361BC3260A`](https://bscscan.com/address/0x7E6c2522fEE4E74A0182B9C6159048361BC3260A#code) |
| **Victim pools** | The two Allbridge stable pools above (BUSD ↔ vUSD, BSC-USD ↔ vUSD) |
| **Attacker EOA** | `0x1804c8AB1F12E6bbf3894d4083f33e07309d1f38` (`tx.origin` / DefaultSender in PoC) |
| **Attacker contract** | `0x5615dEB798BB3E4dFa0139dFa1b3D433Cc23b72f` (PoC `Exploit`) |
| **Attack tx** | `0x7ff1364c3b3b296b411965339ed956da5d17058f3164425ce800d64f1aef8210` |
| **Chain / block / date** | BSC / 26,982,067 / 2023-04-01 |
| **Compiler** | Pool/Bridge: Solidity v0.8.9, optimizer 200 runs |
| **Bug class** | `withdraw()` subtracts equal amounts from both sides of a lopsided pool and leaves an extreme price; the next bridge swap uses it |

> Tokens (both 18-decimals BSC stablecoins): **BUSD** = `0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56`, **BSC-USD (USDT)** = `0x55d398326f99059fF775485246999027B3197955`.
> A second, *non-Allbridge* StableSwap (a Wombat-style pool behind proxy `0x312Bc7eAAF93f1C60Dc5AfC115FcCDE161055fb0`) is used only as a low-slippage venue to round-trip BUSD↔BSC-USD; it is **not** the victim.

---

## TL;DR

Allbridge Core swapped stablecoins through pools. Each pool has two numbers: `tokenBalance`, the real stablecoins, and `vUsdBalance`, a
virtual dollar balance that exists only in the books. If the two are about equal, one token costs about one virtual dollar. If there are
far fewer real tokens than virtual dollars, the token becomes extremely expensive.

The weak point is `withdraw()`. It subtracts **the same amount from both numbers**. That is harmless in a balanced pool. But if one side
is a little smaller, a large withdrawal can bring this side almost to zero while the other side still has a lot.

1. The attacker borrows 7,500,000 BUSD and deposits 5,000,000 of it into the BUSD pool. They now own about 94% of it.
2. They swap 495,784 BSC-USD for BUSD through the bridge. The BUSD pool is now slightly lopsided: 4.83 million real, 5.80 million virtual.
3. They withdraw almost all of their deposit. The pool subtracts 4,830,999 from both sides, and **43.74 real BUSD against 968,132 virtual
   dollars** are left ([output.txt:251-253](output.txt)).
4. They swap 40,000 BUSD through the bridge. The BUSD pool gives **789,378 virtual dollars** for it, and the
   BSC-USD pool pays these out as **789,632 BSC-USD** ([output.txt:281](output.txt)).
5. They withdraw the rest, repay the flash loan and keep **549,874 BUSD** ([output.txt:378](output.txt)).

The withdrawal itself is not where the attacker earns: it pays back about what the deposit cost. The profit comes from step 4, at the
wrong price that the withdrawal left behind.

---

## Background — Allbridge stable pools

There is one `Pool` for each stablecoin. Amounts inside a pool have 3 decimals, so `5,322,629,245` means 5,322,629.245 BUSD.

- `tokenBalance`: the stablecoins in the pool.
- `vUsdBalance`: virtual dollars. They have no token behind them. They are the unit in which pools pay each other.
- `d`: the size of the pool on the StableSwap curve (the formula from Curve). Deposits and withdrawals change it.

A swap from BSC-USD to BUSD goes through both pools: the BSC-USD pool takes the tokens and gives virtual dollars, and the BUSD pool takes the virtual dollars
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
tokenBalance += amountIn;                              // 43.74 + 39,940 BUSD
uint256 vUsdNewAmount = this.getY(tokenBalance);       // the curve: only 178,754 virtual dollars are needed now
if (vUsdBalance > vUsdNewAmount) {
    result = vUsdBalance - vUsdNewAmount;              // ⚠️ 789,378 virtual dollars for 40,000 BUSD
}
```
([Pool.sol:2567-2588](sources/Pool_179aaD/Pool.sol#L2567-L2588))

The other pool accepts virtual dollars from the bridge at its own, normal price. It can't know that they were so cheap.

---

## Root cause

A withdrawal should make the pool **smaller, but not change its price**. For that, it has to take the same *percentage* from both sides. Allbridge's
`withdraw()` took the same *amount*.

The size `d` shows the damage. Before the withdrawal, each LP unit stood for about 2.0 units of `d`. After it, only for 0.45:

| BUSD pool | Before `withdraw()` | After `withdraw()` | Change |
|---|---:|---:|---:|
| `tokenBalance` | 4,831,042,798 | **43,740** | −99.999% |
| `vUsdBalance` | 5,799,131,313 | 968,132,255 | −83.3% |
| LP units | 5,311,045,087 | 480,782,471 | −90.9% |
| `d` | 10,629,090,279 | 216,983,473 | −98.0% |

([output.txt:251-255](output.txt))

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

## Step-by-step attack walkthrough (ground-truth numbers from the trace)

The balances are those of the BUSD pool, in units with 3 decimals.

| # | Step | `tokenBalance` | `vUsdBalance` | Trace |
|---|---|---:|---:|---|
| 1 | Change 2,003,300 BUSD into BSC-USD in another pool, then deposit 5,000,000 BUSD | 5,322,629,245 | 5,306,461,333 | [:49-113](output.txt) |
| 2 | Change 496,700 BUSD into BSC-USD, then deposit 2,000,000 BSC-USD into the BSC-USD pool | same | same | [:122-186](output.txt) |
| 3 | Bridge: 495,784.26 BSC-USD → 490,849.07 BUSD | 4,831,042,798 | 5,799,131,313 | [:197-228](output.txt) |
| 4 | Withdraw 4,830,262,616 LP → 4,830,999.06 BUSD + 554.99 rewards | **43,740** | 968,132,255 | [:233-255](output.txt) |
| 5 | Bridge: 40,000 BUSD → **789,632.12 BSC-USD** | 39,983,740 | 178,754,177 | [:258-290](output.txt) |
| 6 | Withdraw 1,993,728,530 LP from the BSC-USD pool → 1,995,193.05 BSC-USD + 1,237.64 rewards | same | same | [:294-317](output.txt) |
| 7 | Change all BSC-USD into 2,789,971.28 BUSD and repay 7,522,500 | same | same | [:321-378](output.txt) |

### Where the profit comes from

| Item | About, in USD |
|---|---:|
| Step 5: 789,632 received for 40,000 | +749,632 |
| LP units that the attacker left in both pools | −169,600 |
| Flash-loan fee | −22,500 |
| Step 3: cost of the first bridge swap | −4,900 |
| Deposits and withdrawals, compared with their cost | −2,500 |
| Swaps in the other pool | −300 |
| **Profit** | **≈ 549,874** |

The two withdrawals together cost the attacker a little money. The BUSD pool went from 325,707.53 to 43,304.41 BUSD, and the BSC-USD pool from
488,514.69 to 198,236.14 BSC-USD.


---

## Diagrams

```mermaid
flowchart TD
    A["Deposit 5,000,000 BUSD<br/>real 5,322,629 / virtual 5,306,461"] --> B["Swap 495,784 BSC-USD for BUSD<br/>real 4,831,042 / virtual 5,799,131"]
    B --> C["Withdraw: minus 4,830,999 on BOTH sides<br/>real 43.74 / virtual 968,132"]
    C --> D["Swap 40,000 BUSD<br/>the pool gives 789,378 virtual dollars"]
    D --> E["The BSC-USD pool pays<br/>789,632 BSC-USD"]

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
    participant U as BSC-USD pool

    A->>P: deposit 5,000,000 BUSD
    A->>U: deposit 2,000,000 BSC-USD
    A->>B: swap 495,784 BSC-USD for BUSD
    B->>U: take BSC-USD, give 492,670 virtual dollars
    B->>P: take virtual dollars, pay 490,849 BUSD
    A->>P: withdraw 4,830,262,616 LP
    P-->>A: 4,830,999 BUSD
    Note over P: real 43.74, virtual 968,132
    A->>B: swap 40,000 BUSD for BSC-USD
    B->>P: take BUSD, give 789,378 virtual dollars
    B->>U: take virtual dollars
    U-->>A: 789,632 BSC-USD
    A->>U: withdraw 1,993,728,530 LP
    Note over A: repay 7,522,500 BUSD
```

---

## Remediation

1. **Withdraw the same percentage from both sides.** Then a withdrawal doesn't change the price. Allbridge did this in its new version.
2. **Limit how lopsided a pool can become.** This is the fix below. Allbridge added the same check to its swaps.
3. **Check the state after a withdrawal**, not only the amount that is paid out. The value per LP unit for the users who stay must not fall.
4. **Add a waiting time** between a deposit and its withdrawal. The attack needs both in one transaction.

---

## Fix

**Reject any withdraw or swap that leaves the pool's real and virtual balances more than 20:1 apart.**
The BUSD `Pool` gets the balance-ratio guard of the relaunched Allbridge Core `Pool`
(`validateBalanceRatio`) on `withdraw()`, `swapToVUsd()` and `swapFromVUsd()`: after the call, the
smaller of `tokenBalance` and `vUsdBalance` must still be at least 5% (500 BP) of the larger one.
Nothing else changes: no storage variable is added (the threshold is a constant), and the external
interface is the same.

```diff
-    function withdraw(uint256 amountLp) external {
+    function withdraw(uint256 amountLp) external validateBalanceRatio {
 ...
-    function swapToVUsd(address user, uint256 amount) external onlyRouter returns (uint256) {
+    function swapToVUsd(address user, uint256 amount) external onlyRouter validateBalanceRatio returns (uint256) {
 ...
-    function swapFromVUsd(address user, uint256 amount) external onlyRouter returns (uint256) {
+    function swapFromVUsd(address user, uint256 amount) external onlyRouter validateBalanceRatio returns (uint256) {
 ...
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
```

**Why it stops the exploit.** The attacker's first bridge swap is still allowed: it leaves the BUSD
pool at 4,831,042,798 real against 5,799,131,313 virtual units (about 83%). The next call,
`withdraw(4_830_262_616)`, subtracts the same `amountSP` from both balances and would leave 43,740
real units against 968,132,255 virtual ones, about 0.45 BP. That is far below the 500 BP minimum,
so `withdraw()` reverts with `Pool: low token balance`. The revert unwinds the flash loan and every
step before it: the attacker ends with 0 BUSD (549,874 BUSD on the original code), and the BUSD pool
keeps its 325,707.53 BUSD and the BSC-USD pool its 488,514.69 BSC-USD. The pool can no longer reach
the lopsided state in which the second bridge swap bought 789,632 BSC-USD for 40,000 BUSD.

**Provenance.** Allbridge paused Core after the hack and relaunched it with a reworked `Pool`
([`Pool.sol` at commit 13bfc0f](https://github.com/allbridge-io/allbridge-core-evm-contracts/blob/13bfc0fe7a9c69e1a8c45ebca97b6f59685d69d4/contracts/Pool.sol#L84-L94)).
That `Pool` adds the `validateBalanceRatio` modifier to `swapToVUsd()` / `swapFromVUsd()` and
replaces the `_preWithdrawSwap` withdrawal with a proportional one backed by a new `reserves`
ledger, so a withdrawal cannot move the two balances apart. The patch copies the modifier verbatim,
with the threshold as a 500 BP constant (an etched runtime cannot run a constructor or setter),
and also puts it on `withdraw()`: in this old `Pool` the withdrawal is the call that makes the pool
lopsided. The proportional withdrawal needs the new `reserves` ledger and different LP units (new
storage), so it is not part of this minimal patch. Only the BUSD pool is patched; the BSC-USD pool
runs the same code, but the attack already reverts at the BUSD pool.

**Verified with Foundry.** The patched source ([patch/src/Pool.sol](patch/src/Pool.sol)) is
compiled with the on-chain contract's exact compiler settings (it reproduces the deployed bytecode
before patching) and etched over the BUSD pool at the fork block
([patch/runtime/](patch/runtime/0x179aad597399b9ae078acfe2b746c09117799ca0.hex)).
[test/Allbridge_patch.sol](test/Allbridge_patch.sol) runs the unmodified `Exploit` against both
versions:

```bash
_shared/run_poc.sh 2023-04-Allbridge_exp --match-path test/Allbridge_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsBothPools` (control, original code) | PASS: attacker profit 549,874.39 BUSD; BUSD pool 325,707.53 → 43,304.41 BUSD, BSC-USD pool 488,514.69 → 198,236.14 BSC-USD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pool: low token balance`; attacker gain 0, both pools and `tokenBalance` / `vUsdBalance` unchanged |
| `test_patched_lopsidedWithdrawRevertsSmallWithdrawWorks` (the changed step in isolation) | PASS: after the same deposit and bridge swap, the 4,830,262,616 LP withdrawal reverts; a 1,000,000,000 LP withdrawal still pays 1,000,877.15 BUSD and leaves the pool inside the limit |
| `test_patched_depositWithdrawAndSwapStillWork` (functionality) | PASS: deposit 1,000 BUSD and withdraw returns 999.982 BUSD; bridge swaps 1,000 BUSD → 994.62 BSC-USD → 994.01 BUSD |

The PoC's own `test_exploit` fails on this fork state with `CreateCollision` (the historical exploit
contract already sits at its CREATE address), with or without the patch test; the patch test
deploys the same `Exploit` with CREATE2.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" jumps to the balance-ratio check that reverts
inside `withdraw()`.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2023-04-Allbridge_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 26,982,067). `foundry.toml` is configured with a BSC alias that serves historical state at that block; most pruned public RPCs fail with `header not found` / `missing trie node`.
- Result: `[PASS] test_exploit()` with hacker BUSD balance after = `549874391584307393758024` (≈ 549,874 BUSD).

Expected tail:

```
Ran 1 test for test/Allbridge_exp.sol:ContractTest
[PASS] test_exploit() (gas: 2424150)
Logs:
  hacker BUSD bal before attack is        0
  hacker BUSD bal after attack is         549874391584307393758024

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: Beosin Alert — https://twitter.com/BeosinAlert/status/1642372700726505473 ; SlowMist Hacked — https://hacked.slowmist.io/ (Allbridge, BSC, ~$550K).*
