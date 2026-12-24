# Fantasm Finance Exploit — `mint()` Never Checks That the FTM Collateral Was Paid

> **Vulnerability classes:** vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | The PoC turns 100 FSM into 27,808,380,491,957,617,661,247 xFTM (~27,808 xFTM) without paying the 27,362 FTM of collateral they need |
| **Vulnerable contract** | Fantasm `Pool` — `0x880672AB1d46D987E5d663Fc7476CD8df3C9f937`; xFTM token `0xfBD2945D3601f21540DDD85c29C5C3CaF108B96F` |
| **Chain / block / date** | Fantom / 32,971,742 / Mar 2022 |
| **Bug class** | Missing collateral check: `Pool.mint` asks `calcMint()` how much FTM the mint needs, then ignores the answer |

---

## TL;DR

Fantasm's pool let anyone mint xFTM without paying for most of it. A mint had to be backed by two tokens, FTM and FSM. The pool worked out how much FTM was due but never checked that it had been sent. By paying only 100 FSM and no FTM, the attacker received 27,808 xFTM.

The PoC (which borrows 100 FSM from a holder) does this:

```solidity
fsm.transfer(address(this), 100 ether);
fsm.approve(address(pool), type(uint256).max);
pool.mint(100 ether, 1);   // ⚠️ sends no FTM; the pool should demand 27,362 FTM
cheat.roll(32_971_743);
pool.collect();            // claims the unbacked xFTM
```

xFTM was meant to be worth 1 FTM each. At this block the pool's collateral ratio was 98.1%: FTM had to
cover 98.1% of every mint, and FSM the other 1.9%. The 100 FSM did cover their 1.9%. The other 98.1%, about
27,362 FTM, was never paid.

The pool records the mint with `ftmIn: 0` ([output.txt:69](output.txt)):

```
emit Mint(minter: attacker, amount: 27808380491957617661247, ftmIn: 0, fantasmIn: 100000000000000000000, …)
```

One block later (`collect` is block-gated), `pool.collect()` mints the full amount
([output.txt:78](output.txt)):

```
xFTM.mint(attacker, 27808380491957617661247)
After exploit, xFTM balance of attacker: 27808380491957617661247
```

The attacker then holds xFTM that can be redeemed or swapped for FTM.

---

## Root cause

**`mint()` drops one of the values it needs to check.** `calcMint()` returns four numbers: the xFTM to
issue, the FTM that must be paid, the FSM that must be paid, and the fee. `mint()` skips the second one:

```solidity
(uint256 _xftmOut, , uint256 _minFantasmIn, uint256 _ftmFee) = calcMint(_ftmIn, _fantasmIn);
//                ^ _minFtmIn, the FTM owed, is thrown away
require(_minXftmOut <= _xftmOut, "Pool::mint: slippage");
require(_minFantasmIn <= _fantasmIn, "Pool::mint: Not enough Fantasm input");
// there is no matching check for FTM
```

This matters because `calcMint()` sizes the mint from whichever token was sent. With no FTM, it starts from the
FSM:

| `calcMint(0, 100 FSM)` returns | Amount | Checked by `mint()`? |
|---|---:|---|
| `_xftmOut`, the xFTM to issue | 27,808.38 xFTM | Yes, against the caller's minimum |
| `_minFtmIn`, the FTM owed | 27,362.11 FTM | **No** |
| `_minFantasmIn`, the FSM owed | 100 FSM | Yes |

The arithmetic is right: 27,808 xFTM is the correct amount for a user who also pays 27,362 FTM. It becomes
over-issuance only because nobody checks for that payment. The pool even paid the 0.3% minting fee, about 82 FTM,
out of its own reserve ([output.txt:64](output.txt)).

`collect()` adds no protection. It mints whatever `mint()` recorded one block earlier.

---

## Preconditions

- Hold (or prank) a small FSM balance (100 FSM here).
- Minting to be open. `mint` is public, and it accepts a call that sends no FTM.

---

## Diagrams

```mermaid
flowchart TD
    IN["pay 100 FSM and 0 FTM<br/>pool.mint(100e18, 1)"] --> Q["calcMint: issue 27,808 xFTM<br/>needs 100 FSM and 27,362 FTM"]
    Q --> M["mint checks the FSM only<br/>⚠️ the FTM owed is ignored"]
    M --> PEND["pending credit = 27,808 xFTM"]
    PEND --> ROLL["cheat.roll(+1 block)"]
    ROLL --> C["pool.collect()"]
    C --> MK["xFTM.mint(attacker, 27,808 xFTM)"]
    MK --> OUT(["+27,808 xFTM from 100 FSM"])

    style M fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Check every input that the pricing function asks for.** `mint()` must require
   `_minFtmIn <= msg.value`, next to the FSM check it already has.
2. **Don't skip return values silently.** An empty slot in a tuple, as in `(a, , c, d) = f()`, deserves a
   comment that says why the value is not needed.
3. **Test the one-sided cases.** Mint with FTM only, with FSM only and with both, and check each time that the
   reserve grew by the collateral owed.
4. **Add a solvency invariant:** after any mint, the reserve must cover the collateral ratio of all xFTM issued.

---

## Fix

**Require mint() to receive the FTM collateral that calcMint() asks for.** `mint()` now keeps
the second return value of `calcMint()`, `_minFtmIn`, and checks it against `msg.value` next to
the existing FSM check. Nothing else changes: `calcMint()`, the storage layout and the external
interface are untouched.

```diff
     function mint(uint256 _fantasmIn, uint256 _minXftmOut) external payable nonReentrant {
         require(!mintPaused, "Pool::mint: Minting is paused");
         uint256 _ftmIn = msg.value;
         address _minter = msg.sender;
 
-        (uint256 _xftmOut, , uint256 _minFantasmIn, uint256 _ftmFee) = calcMint(_ftmIn, _fantasmIn);
+        (uint256 _xftmOut, uint256 _minFtmIn, uint256 _minFantasmIn, uint256 _ftmFee) = calcMint(_ftmIn, _fantasmIn);
         require(_minXftmOut <= _xftmOut, "Pool::mint: slippage");
+        require(_minFtmIn <= _ftmIn, "Pool::mint: Not enough FTM input");
         require(_minFantasmIn <= _fantasmIn, "Pool::mint: Not enough Fantasm input");
         require(maxXftmSupply >= xftm.totalSupply() + _xftmOut, "Pool::mint: > Xftm supply limit");
```

**Why it stops the exploit.** With `msg.value == 0`, `calcMint(0, 100 FSM)` takes its FSM-only
branch: it prices the whole mint from the FSM side, `xFTM = FSM value / (1 - CR)`, and returns
the FTM that must back the rest, `_minFtmIn = FSM value * CR / (1 - CR)`. At the fork block the
collateral ratio is 98.1%, so 100 FSM were quoted 27,808.38 xFTM against 27,362.11 FTM of
required collateral. The original `mint()` dropped `_minFtmIn`, credited the 27,808.38 xFTM for
the 100 FSM alone (and even paid the 0.3% minting fee, about 82 FTM, out of the reserve), and
`collect()` minted it a block later. With the check the same `pool.mint(100e18, 1)` reverts with
`Pool::mint: Not enough FTM input`: nothing is credited, `collect()` mints nothing, the 100 FSM
are not burned and the reserve is unchanged.

**Provenance.** [CertiK's incident analysis](https://www.certik.com/blog/fantasm-finance) gives
the cause: the minimum FTM input was never checked when minting xFTM. The deployed Pool's source,
in Fantasm's own repository
([`contracts/Pool.sol` at 38d243b](https://github.com/FantasmFinance/fantasm-contracts/blob/38d243b575fbd0b55513cf0d7c1b848c7bf044f5/contracts/Pool.sol#L256-L284)),
shows exactly that: `mint()` discards `_minFtmIn`. Fantasm did not patch this function; it
redeployed a redesigned Pool whose `mint()` takes only ETH and buys the FSM share itself
([commit 655a5a9](https://github.com/FantasmFinance/fantasm-contracts/commit/655a5a974ce0ab707803dcc352031fe5d1b748d1),
10 March 2022). The one-line check above is ours: the minimal change that enforces the missing
condition in the deployed code. The arithmetic in `calcMint()` is not changed, because it is not the
bug.

**Verified with Foundry.** The Pool has no verified source in this page's bundle (Fantom is not
served by the explorer API the Playground uses), so the patch is built from the repository source.
[patch/build-runtime.sh](patch/build-runtime.sh) compiles the original `Pool.sol` with the
repository's settings (solc 0.8.4, optimizer 200 runs, `@openzeppelin/contracts` 4.5.0), checks
that it reproduces the deployed runtime byte for byte apart from the metadata hash, then compiles
[patch/src/contracts/Pool.sol](patch/src/contracts/Pool.sol) into
[patch/runtime/0x880672ab1d46d987e5d663fc7476cd8df3c9f937.hex](patch/runtime/0x880672ab1d46d987e5d663fc7476cd8df3c9f937.hex),
which [test/Fantasm_patch.sol](test/Fantasm_patch.sol) etches over the Pool before running the
same calls as the PoC:

```bash
bash patch/build-runtime.sh
_shared/run_poc.sh 2022-03-Fantasm_exp --match-path test/Fantasm_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_fsmOnlyMintIssuesUnbackedXftm` (control, original code) | PASS: 100 FSM and 0 FTM mint 27,808.38 xFTM; 27,362.11 FTM of collateral was owed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `mint` reverts with `Pool::mint: Not enough FTM input`; attacker 0 xFTM, xFTM and FSM supply and the reserve unchanged |
| `test_patched_mintWithFtmAndFsmStillWorks` (functionality) | PASS: 1,000 FTM plus 3.65 FSM mint the quoted 1,016.31 xFTM; the FTM (less the fee) lands in the reserve and the FSM is burned |

The EVM Playground above has no **Patched** mode for this hack: it needs the Pool's verified
source to show and recompile, and the bundle has none.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Fantasm_exp --mt testExploit -vvvvv
```

- RPC: Fantom archive (block 32,971,742). `foundry.toml` uses `fantom-mainnet.public.blastapi.io`.
- Result: `[PASS] testExploit()` — `After exploit, xFTM balance of attacker: 27808380491957617661247`.

---

*Reference: [CertiK, Fantasm Finance incident analysis](https://www.certik.com/blog/fantasm-finance), Mar 2022.*
