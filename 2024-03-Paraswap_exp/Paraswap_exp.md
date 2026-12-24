# ParaSwap AugustusV6 Exploit — The Caller Check Was Missing in the Branch for Several Pools

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not compile under one `forge test`, so this one was
> extracted. Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [src_util_UniswapV3Utils.sol](sources/AugustusV6_000000/src_util_UniswapV3Utils.sol).

---

## Key info

| | |
|---|---|
| **Loss** | About **$24K** in the whole incident. The real transaction took 6.46 WETH and a whitehat was faster than the attacker. This reproduction asks for 10 WETH and takes **21,382.11 OPSEC** from one user |
| **Vulnerable contract** | ParaSwap **AugustusV6** — [`0x00000000FdAC7708D0D360BDDc1bc7d097F47439`](https://etherscan.io/address/0x00000000FdAC7708D0D360BDDc1bc7d097F47439#code) |
| **Victim (stolen-from)** | OPSEC token holders who had granted `OPSEC.approve(AugustusV6, …)` — e.g. `0x0cc396F558aAE5200bb0aBB23225aCcafCA31E27` (24,000 OPSEC approved) |
| **Attacker EOA** | `0xfde0d1575ed8e06fbf36256bcdfa1f359281455a` (whitehat) |
| **Attacker contract** | `0x6980a47bee930a4584b09ee79ebe46484fbdbdd0` |
| **Attack tx** | [`0x35a73969f582872c25c96c48d8bb31c23eab8a49c19282c67509b96186734e60`](https://etherscan.io/tx/0x35a73969f582872c25c96c48d8bb31c23eab8a49c19282c67509b96186734e60) (frontran by a whitehat in the live case) |
| **Chain / block / date** | Ethereum mainnet / **19,470,560** / **March 26, 2024** |
| **Compiler** | AugustusV6 compiled with **Solidity 0.8.22**; PoC with Solc 0.8.34 (`evm_version = cancun`) |
| **Bug class** | The swap callback checks its caller only when `data` describes one pool. With several pools it does no check and takes the payer from `data` |

---

## TL;DR

ParaSwap is a service that trades tokens for its users. Users give its contract **AugustusV6** permission to spend their tokens.

When AugustusV6 trades in a Uniswap V3 pool, the pool calls it back: "I have sent the output, now pay me." AugustusV6 answers this in
`uniswapV3SwapCallback()`. The message contains `data`, and `data` says **who pays**.

So this function must accept calls only from a real pool. It has two branches:

| Length of `data` | Meaning | Is the caller checked? |
|---|---|---|
| Up to 160 bytes | One pool: pay it | **Yes** |
| More than 160 bytes | A trade over several pools: start the next one | **No** |

1. The attacker calls the function directly with 256 bytes. This selects the branch without a check ([output.txt:1606](output.txt)).
2. In `data` they name a stranger as payer: a user who had given AugustusV6 permission for 24,000 OPSEC.
3. AugustusV6 starts a trade in a real OPSEC/WETH pool, with the attacker as receiver ([output.txt:1607](output.txt)).
4. The pool sends **10 WETH** to the attacker and calls AugustusV6 back. This time the caller really is a pool, so the check passes.
5. AugustusV6 pays the pool with **21,382.11 OPSEC** of the user ([output.txt:1617](output.txt)).

The attacker needs no money of their own.

---

## Background — what AugustusV6 does

A Uniswap V3 pool sends the output first and asks for the payment afterwards. It asks through a function of the contract that started the trade:
`uniswapV3SwapCallback(amount0, amount1, data)`. The pool passes on `data` unchanged.

For a trade over several pools with a fixed output, AugustusV6 works backwards:

1. Trade in the **last** pool. It asks for payment.
2. To pay, trade in the pool **before** it, inside the callback. This pool sends its output directly to the last pool.
3. The first pool asks for payment too. Now the user pays.

So a callback has two possible tasks: *start the next trade* (step 2) or *pay* (step 3). The length of `data` decides which one. As long as more than one pool is left in `data`, the first task
is chosen.

---

## The vulnerable code

### 1. The branch for several pools has no check

```solidity
function uniswapV3SwapCallback(int256 amount0Delta, int256 amount1Delta, bytes calldata data) external {
    ...
    if (data.length > 160 && !isPermit2) {
        address payer;
        assembly {
            payer := calldataload(164)          // ⚠️ the payer comes from the message
        }
        // Recursive call swapExactAmountOut
        _callUniswapV3PoolsSwapExactAmountOut(amount0Delta > 0 ? -amount0Delta : -amount1Delta, data, payer);
                                                // ⚠️ nobody has checked who sent the message
    } else {
```
([UniswapV3Utils.sol:66-82](sources/AugustusV6_000000/src_util_UniswapV3Utils.sol#L66-L82), shortened)

### 2. The branch for one pool has the check

```solidity
    } else {
        assembly {
            let poolAddress := caller()
            ...
            // Check if the caller matches the computed address (and revert if not)
            if xor(poolAddress, computedAddress) { ... revert(0, 4) }   // InvalidCaller()
```
([UniswapV3Utils.sol:83-134](sources/AugustusV6_000000/src_util_UniswapV3Utils.sol#L83-L134), shortened)

The function calculates the address that Uniswap's pool with these two tokens and this fee must have, and compares it with the caller. This check is correct. It is only in the wrong place: after the
`else`.

### 3. The payment

```solidity
let fromAddress := calldataload(164)
...
// transferFrom(fromAddress, poolAddress, amount)
```
([UniswapV3Utils.sol:153-209](sources/AugustusV6_000000/src_util_UniswapV3Utils.sol#L153-L209), shortened)

---

## Root cause — why it was possible

**`data` may be trusted only if it comes from a real pool.** A real pool only passes on what AugustusV6 gave it before. The code relies on this, and in
one branch it makes sure that it is true. In the other branch it doesn't.

It is easy to think that the check in step 4 should have stopped the attack. It doesn't, because at that moment everything is normal: a real pool calls back in a
trade that AugustusV6 really started. The error happened one call earlier, when AugustusV6 started this trade for a stranger.

**What is not the error:**

- *The function is public.* It has to be, because pools must be able to call it.
- *The payer is part of `data`.* This is common in routers, and it is safe once the caller is checked.
- *The pool.* It follows the rules of Uniswap V3 and gets its full payment.

---

## Preconditions

- **Users who have given AugustusV6 permission** to spend a token. The user in this example had 37,415 OPSEC and a permission for 24,000.
- **A Uniswap V3 pool** where this token can be sold.

Nothing else. The attacker needs no tokens, no flash loan and no special timing.

---

## Attack walkthrough (numbers from [output.txt](output.txt))

The attacker's `data` has eight words of 32 bytes:

| Word | Value | Use |
|---|---|---|
| 0 | Attacker | Receives the output |
| 1 | The user `0x0cc396…` | **Pays** |
| 2–4 | wTAO, WETH, 0.3% | Never read. They only make `data` long enough |
| 5–7 | OPSEC, WETH, 1% | The pool for the "next" trade |

| # | Step | Trace |
|---|---|---|
| 1 | Attacker → AugustusV6: `uniswapV3SwapCallback(0, 10 WETH, data)` | [:1606](output.txt) |
| 2 | AugustusV6 → OPSEC/WETH pool: `swap()`, 10 WETH to the attacker | [:1607](output.txt) |
| 3 | Pool → attacker: 10 WETH | [:1608-1609](output.txt) |
| 4 | Pool → AugustusV6: callback, 21,382.11 OPSEC to pay. `data` now has 160 bytes and the check passes | [:1616](output.txt) |
| 5 | AugustusV6: `transferFrom(user, pool, 21,382.11 OPSEC)` | [:1617-1618](output.txt) |

### Profit / loss accounting (per PoC call)

| | Before | After | Change |
|---|---:|---:|---:|
| User, OPSEC | 37,415.57 | 16,033.46 | **−21,382.11** |
| User, permission left | 24,000.00 | 2,617.89 | −21,382.11 |
| Attacker, WETH | 0 | 10 | **+10** |

The pool paid 10 WETH and got OPSEC for it at its normal price. So the whole loss is with the user.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant R as AugustusV6
    participant P as OPSEC/WETH pool
    participant U as User (gave permission)

    A->>R: uniswapV3SwapCallback(0, 10 WETH, 256 bytes)
    Note over R: branch for several pools: no check
    R->>P: swap(receiver = attacker, 10 WETH)
    P-->>A: 10 WETH
    P->>R: uniswapV3SwapCallback(21,382 OPSEC, 160 bytes)
    Note over R: branch for one pool: caller is a real pool, OK
    R->>U: transferFrom(user, pool, 21,382 OPSEC)
    U-->>P: 21,382 OPSEC
```

### One function, two branches

```mermaid
flowchart TD
    I["uniswapV3SwapCallback(data)"] --> Q{"More than 160 bytes?"}
    Q -- "no" --> C{"Is the caller<br/>the right pool?"}
    C -- "no" --> X(["Stop: InvalidCaller"])
    C -- "yes" --> P["Payer pays the pool"]
    Q -- "yes" --> N["No check (the bug)"]
    N --> S["Start a new trade,<br/>the payer comes from data"]
    S --> P

    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S fill:#ffcdd2,stroke:#c62828
    style X fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic value

- **256 bytes of `data`:** more than 160, so the branch without a check is used.
- **`amount0Delta = 0`, `amount1Delta = 10e18`:** AugustusV6 takes the second number as "the amount that the next pool must deliver". In the real transaction it was
  6.46 WETH. The reproduction uses 10.
- **`0x80…` in front of the OPSEC address:** this bit gives the direction of the trade.
- **1% fee (10000):** together with the two tokens, it identifies the pool.

---

## Remediation

1. **Check the caller first**, before the function decides anything. ParaSwap did this in AugustusV6.1, and it is the fix below.
2. **Remember the running trade.** The contract can note before each `swap()` which pool may call back. Then a callback without a trade is impossible.
3. **Test each branch** with a direct call from a stranger. Such a test for more than one pool would have found this error.
4. **For users:** give only the permission that a trade needs, and remove old ones.

---

## Fix

**Check that the callback's caller is the pool named in data before any branch runs.** The
`InvalidCaller()` check in `uniswapV3SwapCallback()` (`msg.sender` must be the CREATE2 address of
the canonical UniswapV3 pool for the `token0`, `token1` and `fee` in `data`) moves from the
single-pool `else` branch to the top of the function, so it now also guards the multi-hop branch
(`data.length > 160`). The check itself is unchanged; no storage, immutable, constructor or
interface changes. This is the fix ParaSwap shipped in AugustusV6.1
([verified source](https://etherscan.io/address/0x000db803a70511e09da650d4c0506d0000100000#code)).

```diff
         uint256 uniswapV3FactoryAndFF = UNISWAP_V3_FACTORY_AND_FF;
         uint256 uniswapV3PoolInitCodeHash = UNISWAP_V3_POOL_INIT_CODE_HASH;
         address permit2Address = PERMIT_2;
+        address poolAddress;
         bool isPermit2 = data.length == 512;
+
+        // Check if the caller is a UniswapV3Pool deployed by the canonical UniswapV3Factory
+        //solhint-disable-next-line no-inline-assembly
+        assembly {
+            // Pool address
+            poolAddress := caller()
+
+            // Get free memory pointer
+            let ptr := mload(64)
+            ...                                   // same CREATE2 computation as before (moved, unchanged)
+            mstore(ptr, keccak256(ptr, 85)) // 21 + 32 + 32
+
+            // Get the first 20 bytes of the computed address
+            let computedAddress := and(mload(ptr), 0xffffffffffffffffffffffffffffffffffffffff)
+
+            // Check if the caller matches the computed address (and revert if not)
+            if xor(poolAddress, computedAddress) {
+                mstore(0, 0x48f5c3ed00000000000000000000000000000000000000000000000000000000) // store the selector
+                    // (error InvalidCaller())
+                revert(0, 4) // revert with error selector
+            }
+        }
+
         // Check if data length is greater than 160 bytes (1 pool)
         // We pass multiple pools in data when executing a multi-hop swapExactAmountOut
         if (data.length > 160 && !isPermit2) {
 ...
                 let amount
-                // Pool address
-                let poolAddress := caller()
 
                 // Get free memory pointer
                 let ptr := mload(64)
 
-                // We need make sure the caller is a UniswapV3Pool deployed by the canonical UniswapV3Factory
-                ...                               // the same block, removed from the single-pool branch
-                if xor(poolAddress, computedAddress) {
-                    mstore(0, 0x48f5c3ed00000000000000000000000000000000000000000000000000000000) // store the selector
-                        // (error InvalidCaller())
-                    revert(0, 4) // revert with error selector
-                }
-
                 // If the caller is the computed address, then we can safely assume that the caller is a UniswapV3Pool
```

The full diff is [patch/fix.diff](patch/fix.diff) (92 changed lines, almost all of them the same
41-line block moving up).

**Why it stops the exploit.** The attacker sends 256 bytes of `data`, so the original code took the
multi-hop branch, which never checked the caller: it read the payer (the victim) from `data`, called
`swap()` on the OPSEC/WETH 1% pool (`0x45f4…b8f`, the pool in `data` bytes 160–255) with the attacker
as recipient, and when that real pool called back, the single-pool check passed and the victim's
OPSEC paid for it. (The
wTAO/WETH/3000 words in `data` were never read by the original code.) With the check first, the
attacker's own call is checked against the pool named in `data` bytes 64–159 (wTAO/WETH 0.3%), and the
attacker is not that pool, so the call reverts with `InvalidCaller()` before any swap starts. The
victim keeps all 37,415.57 OPSEC and the 24,000 OPSEC allowance; the attacker gets 0 WETH instead
of 10. Only a genuine pool can now enter either branch, and a pool only calls back the contract that
called its `swap()`.

**Provenance.** ParaSwap paused the V6 API, rescued at-risk funds with a whitehat operation and
went back to Augustus V5; AugustusV6.1 (deployed 2024-05-27, block 19,960,914) contains this fix in
`src/util/UniswapV3Utils.sol`. The patch adopts only the moved check, verbatim. V6.1's other edits to
the same function are left out: a `whenNotPaused` modifier (new pause state, not this bug) and a
Permit2 refactor that removes the `PERMIT_2` immutable and changes the constructor, which cannot be
applied to the deployed runtime and fixes an unrelated Permit2 field. Remediation item 2 above
(remembering the running trade) would also work but is not what ParaSwap shipped.

**Verified with Foundry.** The patched source
([patch/src/src/util/UniswapV3Utils.sol](patch/src/src/util/UniswapV3Utils.sol)) is compiled
together with the other 46 verified AugustusV6 files using the settings that reproduce the on-chain
bytecode (solc 0.8.22, via-IR, 1,000,000 optimizer runs, `shanghai`, no metadata hash), with the
immutables carried over from the deployed code
([patch/runtime/](patch/runtime/0x00000000fdac7708d0d360bddc1bc7d097f47439.hex)).
[test/Paraswap_patch.sol](test/Paraswap_patch.sol) etches it over AugustusV6 at the fork block and
runs the same attack:

```bash
_shared/run_poc.sh 2024-03-Paraswap_exp --match-path test/Paraswap_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_callbackDrainsApprover` (control, original code) | PASS: attacker gets 10 WETH; victim loses 21,382.11 OPSEC of its 24,000 allowance |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `InvalidCaller()`; attacker 0 WETH, victim keeps 37,415.57 OPSEC and the full 24,000 allowance, pool untouched |
| `test_patched_exactOutSwapStillWorks` (functionality) | PASS: `swapExactAmountOutOnUniswapV3` buys exactly 1 WETH for 1,845.92 of the caller's OPSEC through the same pool |
| `test_patched_exactInSwapStillWorks` (functionality) | PASS: `swapExactAmountInOnUniswapV3` sells exactly 1,000 OPSEC for 0.5421 WETH |
| `test_patched_singlePoolCallbackStillChecked` (functionality) | PASS: a direct call with single-pool `data` is still rejected with `InvalidCaller()` |

The EVM Playground above has no **Patched** mode for this hack: it shows AugustusV6 as bytecode
only (Etherscan flags it as a proxy, so the Playground has no source view to patch).

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile together under `forge test`):

```bash
_shared/run_poc.sh 2024-03-Paraswap_exp --mt testExploit -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (the fork block 19,470,560 is from
  March 2024). `foundry.toml` uses Infura (`mainnet = "https://ethereum-rpc.publicnode.com..."`);
  most pruned public RPCs will fail with `header not found`.
- Result: `[PASS] testExploit()`.

Expected tail (from [output.txt](output.txt)):

```
Ran 1 test for test/Paraswap_exp.sol:ContractTest
[PASS] testExploit() (gas: 311942)
Logs:
  Exploiter WETH balance before attack: 0.000000000000000000
  Victim OPSEC balance before attack: 37415.569780101599881831
  Victim approved OPSEC amount before attack: 24000.000000000000000000
  Victim OPSEC balance after attack: 16033.457013860628646781
  Victim approved OPSEC amount after attack: 2617.887233759028764950
  Exploiter WETH balance after attack: 10.000000000000000000

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 13.13s
```

---

*References: Neptune Mutual, "Analysis of the ParaSwap Exploit"
(<https://medium.com/neptune-mutual/analysis-of-the-paraswap-exploit-1f97c604b4fe>);
attack tx on Etherscan
(<https://etherscan.io/tx/0x35a73969f582872c25c96c48d8bb31c23eab8a49c19282c67509b96186734e60>).*
