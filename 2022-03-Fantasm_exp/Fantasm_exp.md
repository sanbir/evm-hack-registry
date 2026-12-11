# Fantasm Finance Exploit — Decimal Miscalculation in `mint` Over-issues xFTM

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).

---

## Key info

| | |
|---|---|
| **Loss** | The PoC turns 100 FSM into 27,808,380,491,957,617,661,247 xFTM (~27,808 xFTM) via a decimal bug |
| **Vulnerable contract** | Fantasm `Pool` — `0x880672AB1d46D987E5d663Fc7476CD8df3C9f937`; xFTM token `0xfBD2945D3601f21540DDD85c29C5C3CaF108B96F` |
| **Chain / block / date** | Fantom / 32,971,742 / Mar 2022 |
| **Bug class** | Decimal/precision error — `Pool.mint` computes `_xftmOut` with the wrong decimal scaling, so the attacker receives far more xFTM than the FSM deposited should yield; the excess is then `collect()`-able. |

---

## TL;DR

The attacker (pranked as a holder of 100 FSM) calls:

```solidity
fsm.transfer(address(this), 100 ether);
fsm.approve(address(pool), type(uint256).max);
pool.mint(100 ether, 1);   // ⚠️ decimal error: _xftmOut computed too large
cheat.roll(32_971_743);
pool.collect();            // claims the over-issued xFTM
```

`pool.mint(amount, minOut)` mints xFTM against a FSM deposit. The amount of xFTM to credit
(`_xftmOut`) is computed with a **decimal mismatch** (FSM/xFTM/FTM scaling factors inconsistent), so
the `mint` records a **pending credit of 27,808,380,491,957,617,661,247** xFTM against only 100 FSM of
input. After rolling one block (`collect` is block-gated), `pool.collect()` mints that full pending
credit:

```
xFTM.mint(attacker, 27808380491957617661247)
emit Transfer(0x0 → attacker, 27808380491957617661247)
After exploit, xFTM balance of attacker: 27808380491957617661247
```

The attacker then has a massive xFTM position (redeemable/swap-able for FTM) for a 100 FSM cost — a
direct value extraction caused purely by the arithmetic in `mint`.

---

## Root cause

A **precision/decimal error in the mint-output calculation.** Fantasm's `mint` derives `_xftmOut` from
the deposited FSM amount and the pool's exchange parameters, but mixes decimal factors (e.g. divides by
`1e18` where it should divide by `1e9`, or omits a scaling factor), inflating the credited xFTM by
orders of magnitude. Combined with a `collect()` that simply mints whatever `mint()` recorded as
pending, the over-issuance becomes withdrawable.

Key contributing design issues:
- No sanity cap on `_xftmOut` relative to pool reserves / FSM deposited.
- The mint→collect split (pending credit, block-gated claim) trusts the pending-credit value computed in
  `mint` without re-validating it at `collect` time.

---

## Preconditions

- Hold (or prank) a small FSM balance (100 FSM here).
- The pool's mint math to be reachable permissionlessly (it is — `mint` is the public entry point).

---

## Diagrams

```mermaid
flowchart TD
    IN["deposit 100 FSM<br/>pool.mint(100e18, 1)"] --> M["mint math: _xftmOut = f(FSM, params)<br/>⚠️ decimal mismatch → 2.78e22"]
    M --> PEND["pending credit[attacker] = 2.78e22 xFTM"]
    PEND --> ROLL["cheat.roll(+1 block)"]
    ROLL --> C["pool.collect()"]
    C --> MK["xFTM.mint(attacker, 2.78e22)"]
    MK --> OUT(["+27,808 xFTM from 100 FSM"])

    style M fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style OUT fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Fix the decimal scaling** in `_xftmOut` (consistent use of `1e18` vs `1e9`, and unit-test the
   expected output for a known input).
2. **Re-validate at `collect()`**: recompute the claimable amount against current reserves and the
   pending-credit inputs; never trust a stale over-large number.
3. **Cap mint output** to a sane fraction of pool reserves; revert on absurd outputs.
4. **Property tests**: `mint(x)` should never yield more xFTM than the pool can physically honour.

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
condition in the deployed code. Note that the arithmetic in `calcMint()` is not the bug: the
"decimal mismatch" described in Root cause and Remediation item 1 above does not appear in the
source. The quoted 27,808 xFTM is the correct amount for a mint that also pays the 27,362 FTM; it
becomes over-issuance only because that FTM was never collected.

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

*Reference: Fantasm Finance `mint` decimal-miscalculation exploit, Mar 2022.*
