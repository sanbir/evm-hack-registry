# MINER (ERC-X) Exploit — Sending Tokens to Yourself Created New Ones

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/state-update · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many PoCs
> that do not whole-compile, so this one was extracted).
> Full compiler/run log: [output.txt](output.txt).
> Verified vulnerable source: [ERC_X.sol](sources/ERC_X_E77EC1/ERC_X.sol).
> Victim AMM source: [contracts_UniswapV3Pool.sol](sources/UniswapV3Pool_732276/contracts_UniswapV3Pool.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About 140 ETH in all attack transactions (public report). This reproduction shows one of them: **27.078 WETH** ([output.txt:1570](output.txt#L1570)) |
| **Vulnerable contract** | `MINER` / `ERC_X` — [`0xE77EC1bF3A5C95bFe3be7BDbACfe3ac1c7E454CD`](https://etherscan.io/address/0xE77EC1bF3A5C95bFe3be7BDbACfe3ac1c7E454CD#code) |
| **Victim pool** | MINER / WETH Uniswap V3 pool — [`0x732276168b421D4792E743711E1A48172EA574a2`](https://etherscan.io/address/0x732276168b421D4792E743711E1A48172EA574a2) |
| **Attacker EOA** | [`0xea75AeC151f968b8De3789CA201a2a3a7FaeEFbA`](https://etherscan.io/address/0xea75aec151f968b8de3789ca201a2a3a7faeefba) |
| **Attacker contract** | [`0xbFF51c9c3D50d6168dFEF72133f5dbda453eBf29`](https://etherscan.io/address/0xbff51c9c3d50d6168dfef72133f5dbda453ebf29) |
| **Attack tx** | [`0x75e3aeb00df69882a1b15d424e5e642650326ca3b923d7fd1922d57c51bc2c78`](https://etherscan.io/tx/0x75e3aeb00df69882a1b15d424e5e642650326ca3b923d7fd1922d57c51bc2c78) |
| **Chain / block / date** | Ethereum mainnet / fork at **19,226,507** (`19_226_508 - 1`) / Feb 2024 |
| **Compiler** | Token: Solidity v0.8.24 (optimizer, 100000 runs); Pool: v0.7.6 |
| **Bug class** | Old balance used after a change: for a transfer to yourself, the token adds the amount but forgets the deduction |

> **A note on the trace.** `output.txt` contains only the balances before and after the attack: 0 and 27.077994095269408515 WETH
> ([output.txt:1569-1570](output.txt#L1569-L1570)). All other numbers on this page come from the source code and from our tests. See
> the Fix section.

---

## TL;DR

In the MINER token, you could send tokens to **yourself**, and then you had more of them. The transfer function read both balances
at the start. It wrote the smaller balance for the sender, and then the larger balance for the receiver. If both are the same
address, the second line simply overwrites the first one. The deduction is lost.

1. The attacker has 3.57 MINER.
2. They sell 1,000 MINER in the Uniswap V3 pool. They don't have so many. But Uniswap V3 sends the WETH first and asks for the
   payment afterwards.
3. Now they must pay 1,000 MINER. In a loop they send 0.5 MINER to the pool and then **0.5 MINER to themselves**. The second transfer
   gives them back what the first one took.
4. After 2,000 rounds the pool has its 1,000 MINER. The attacker still has 3.57 MINER, and **27.08 WETH**.

---

## Background — what `MINER` / `ERC_X` is

MINER is a mixture of a normal token and an NFT. For each whole token in your wallet you automatically own one NFT. If your
balance falls below the next whole number, an NFT is destroyed. If it rises, a new one is created. This is called ERC-X, similar to
ERC-404. Because of this, the project wrote its own transfer function instead of using a well-tested one.

**Uniswap V3** has a special order for a swap: (1) the pool sends you what you buy, (2) it calls your contract, (3) it checks that it
received the payment. This is safe, as long as the tokens are honest.

---

## The vulnerable code

```solidity
uint256 fromBalance = _balances[from];
uint256 toBalance = _balances[to];            // for from == to: the same balance, before the deduction
...
unchecked {
    _balances[from] = fromBalance - value;    // 3.5 - 0.5 = 3.0

    _balances[to] = toBalance + value;        // ⚠️ 3.5 + 0.5 = 4.0 overwrites the 3.0
}
```
([ERC_X.sol:1940-1953](sources/ERC_X_E77EC1/ERC_X.sol#L1940-L1953))

---

## Root cause — why it was possible

**The function uses a balance that it has read before the change.** For two different addresses this is no problem. For a transfer to
yourself it is wrong:

| `transfer(myself, 0.5)` with a balance of 3.5 | Correct | MINER |
|---|---:|---:|
| Read the balance as sender and as receiver | 3.5 | 3.5 and 3.5 |
| Deduct | 3.0 | 3.0 |
| Add | 3.0 + 0.5 = **3.5** | 3.5 + 0.5 = **4.0** |

Each such transfer creates new tokens. The standard library of OpenZeppelin writes `_balances[to] += value`. This reads the
balance again and is correct.

### What is not the cause

- **The NFT part.** An older version of this page said that the attacker created value because NFTs were created and
  destroyed unequally. This isn't so. The attacker's balance is 3.572592720467130237 MINER before and after the loop. The
  1,000 MINER for the pool come from the 2,000 transfers to themselves, 0.5 MINER each.
- **The fractions.** 0.5 MINER is used because the attacker owns only 3.57. Any other amount works too.
- **Uniswap's "send first" rule.** It is normal. It only saves the attacker a second transaction.

---

## Preconditions

- A transfer to yourself is allowed.
- The attacker owns a few MINER. They use the same ones again and again.
- A pool with WETH exists.
- No flash loan is needed.

---

## Attack walkthrough

The attack is one call of `pool.swap()` ([test/Miner_exp.sol:52-73](test/Miner_exp.sol#L52-L73)):

```solidity
function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external {
    for (uint256 i = 0; i < 2000; i++) {
        MINER.transfer(address(pool), 499_999_999_999_999_999);  // pay 0.5 MINER to the pool
        MINER.transfer(address(this), 499_999_999_999_999_999);  // get 0.5 new MINER
    }
}
```

| # | Step | MINER of the attacker | WETH of the attacker |
|---|---|---:|---:|
| 1 | Start | 3.5726 | 0 |
| 2 | `pool.swap()`: sell 999.999999999999998 MINER | 3.5726 | 0 |
| 3 | The pool sends the WETH first | 3.5726 | **27.0780** |
| 4 | The pool calls the attacker and waits for the MINER | 3.5726 | 27.0780 |
| 5 | Send 0.5 MINER to the pool | 3.0726 | 27.0780 |
| 6 | **Send 0.5 MINER to yourself** | **3.5726** | 27.0780 |
| 7 | Steps 5 and 6, 2,000 times | 3.5726 | 27.0780 |
| 8 | The pool checks: 1,000 MINER have arrived. Everything is fine | 3.5726 | **27.0780** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker (3.57 MINER)
    participant P as Uniswap V3 pool
    participant M as MINER token

    A->>P: swap: sell 1,000 MINER
    P-->>A: 27.08 WETH, sent first
    P->>A: now pay 1,000 MINER
    loop 2,000 times
        A->>M: transfer 0.5 to the pool
        A->>M: transfer 0.5 to myself
        rect rgb(255,235,238)
        Note over M: the deduction is overwritten,<br/>0.5 new MINER appear
        end
    end
    P->>P: 1,000 MINER received, OK
```

### Where the deduction is lost

```mermaid
flowchart TD
    R["Read: from = 3.5, to = 3.5<br/>(the same address)"] --> D["Write: from = 3.0"]
    D --> Q{"Which balance does<br/>the next line use?"}
    Q -- "the old one, 3.5 (MINER)" --> B["Write: to = 4.0<br/>0.5 tokens out of nothing"]
    Q -- "the current one, 3.0 (fixed)" --> G["Write: to = 3.5<br/>nothing has changed"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **499,999,999,999,999,999** (just under 0.5 MINER): with it, the few MINER of the attacker are always enough for the next
  payment.
- **2,000 rounds**: 2,000 × 0.5 = 1,000 MINER, the price of the swap.
- **999,999,999,999,999,998,000**: exactly the sum of these 2,000 payments.
- **The large price limit**: it means "sell everything, at any price".

---

## Remediation

1. **Read the balance again after the deduction**, or write `_balances[to] += value`. See the Fix section.
2. **Test a transfer to yourself in every token.** Your balance must stay the same.
3. **Test that the sum of all balances never changes** in a transfer. A random test finds this bug in seconds.
4. **Use a well-tested library for the balances.** Build the special NFT part on top of it.

---

## Fix

**Read the receiver's balance after the sender has been debited.** `_update()` now re-reads
`_balances[to]` after writing `_balances[from]`, instead of crediting the `toBalance` snapshot
it took before the debit. One line changes, in place of a blank line: no storage layout change,
no interface change, no new guard, and normal transfers between two addresses behave exactly as
before.

```diff
         unchecked {
             // Overflow not possible: value <= fromBalance <= totalSupply.
             _balances[from] = fromBalance - value;
-
+            toBalance = _balances[to]; // re-read after the debit: when from == to, never credit a stale balance
             // Overflow not possible: balance + value is at most totalSupply, which we know fits into a uint256.
             _balances[to] = toBalance + value;
         }
```

**Why it stops the exploit.** The attack does not depend on NFT rounding: it depends on
self-transfers. `_update()` read both balances up front, so for `transfer(self, x)` with
`from == to` it wrote `b - x` and then overwrote it with the stale `b + x`, adding `x` MINER
each time. In the callback each `transfer(self, 0.499999999999999999)` refilled the 0.5 MINER the
previous line had just sent to the pool, so a 3.572592720467130237 MINER seed paid the swap's
999.999999999999998 MINER and the attack kept 27.077994095269408515 WETH. With the fix the
self-transfer credits the already-debited balance and is a no-op. The seed covers 7 deposits;
the 7th self-transfer that follows finds only 0.072592720467130244 MINER, so `_update()` reverts with `ERC20InsufficientBalance`,
the swap unwinds and the pool keeps its WETH. Re-reading `toBalance` also makes the self-transfer's
NFT mint count equal its burn count, so the NFT count stays at one per whole token.

**Provenance.** [Verichains' post-mortem](https://blog.verichains.io/p/miner-project-attacked-by-vulnerabilities)
identifies the cause: when `from` and `to` are the same address, `_update()` writes the
recipient balance from the stale `toBalance` value. Neither the post-mortem nor any source we found
publishes a fixed MINER contract or fix commit, so this code change is ours. It is the pattern
bZx shipped for the same bug in its iToken (see the `2020-09-bzx` fix) and the one OpenZeppelin's
ERC20 `_update` uses (`_balances[to] += value`); a `require(from != to)` guard would also stop
it but would make ordinary self-transfers revert. In
the vulnerable run the attacker's balance is the same 3.572592720467130237 MINER before and
after the loop, so the ~1,000 MINER paid to the pool came from the 2,000 self-transfers, each
adding 0.499999999999999999 MINER.

**Verified with Foundry.** The patched source ([patch/src/ERC_X.sol](patch/src/ERC_X.sol)) is
compiled with the on-chain contract's exact settings (solc 0.8.24, optimizer 100000 runs),
immutables carried over, and etched over MINER at the PoC's fork block
([patch/runtime/](patch/runtime/0xe77ec1bf3a5c95bfe3be7bdbacfe3ac1c7e454cd.hex)).
[test/Miner_patch.sol](test/Miner_patch.sol) runs the PoC's attack against both versions.
The vulnerable attack burns ~825M gas, above the fork block's 30M gas limit that forge 1.x
enforces by default, so the run needs `--disable-block-gas-limit` (the original
`test/Miner_exp.sol` needs it too):

```bash
_shared/run_poc.sh 2024-02-Miner_exp --disable-block-gas-limit -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: attacker gains 27.077994095269408515 WETH, the pool loses the same; attacker MINER 3.572592720467130237 before and after |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20InsufficientBalance(attacker, 0.072592720467130244, 0.499999999999999999)`; attacker gets 0 WETH, pool WETH and MINER unchanged |
| `test_patched_selfTransferIsNoOp` (functionality) | PASS: 11 self-transfers leave the 3.572592720467130237 MINER balance and the 3 NFTs unchanged |
| `test_patched_transferBetweenHolders` (functionality) | PASS: 3 MINER to alice mints her 3 NFTs; alice sends bob 1.5 MINER, she keeps 1.5 and 1 NFT, he gets 1.5 and 1 NFT |
| `testExploit` (original PoC, original code) | PASS: 27077994095269408515 wei WETH |

**No in-browser replay.** This page has no EVM Playground, so there is no Patched mode to try here; the Foundry test above is what verifies the fix.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella
DeFiHackLabs repo has many PoCs that fail to whole-compile under a single
`forge test`):

```bash
_shared/run_poc.sh 2024-02-Miner_exp --mt testExploit -vvvvv
```

- Network: Ethereum **mainnet** fork at block `19_226_508 - 1`
  ([test/Miner_exp.sol:46](test/Miner_exp.sol#L46)). An archive RPC is required to
  serve historical state at that block.
- `evm_version` must be **shanghai** (noted in the PoC) so the V3 pool
  (Solidity 0.7.6) and the token (0.8.24) both behave as on-chain.
- Result: `[PASS] testExploit()` and the attack contract's WETH balance prints
  `27077994095269408515` wei.

Expected tail ([output.txt:1566-1570](output.txt#L1566-L1570)):

```
Ran 1 test for test/Miner_exp.sol:ContractTest
[PASS] testExploit() (gas: 824691195)
Logs:
  Attacker ETH balance before exploit: 0
  Attacker ETH balance affter exploit: 27077994095269408515
```

---

*Bug class: ERC-404 / "ERC-X" hybrid fractional-transfer NFT mint/burn
asymmetry, monetized via a Uniswap V3 swap callback whose `IIA` check trusts a
raw input-balance delta. References: PoC `@KeyInfo` header
([test/Miner_exp.sol:7-14](test/Miner_exp.sol#L7-L14)); analysis tweet
`https://twitter.com/Phalcon_xyz/status/1757777340002681326`.*
