# Bacon Protocol Exploit — Reentrancy via ERC-1820 `tokensReceived` in `lend`/`redeem`

> **Vulnerability classes:** vuln/reentrancy/single-function

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Pool](sources/Pool16_366049) (Bacon pool),
> [TransparentUpgradeableProxy](sources/TransparentUpgradeableProxy_b89195) (bacon token).

---

## Key info

| | |
|---|---|
| **Loss** | ~$1M USDC (the test extracts 957,786,585,605 = ~$957.8K USDC) |
| **Vulnerable contract** | Bacon `Pool` — `0x3660490…` (proxy `0xb8919522331C59f5C16bDfAA6A121a6E03A91F62`) |
| **Flash source** | USDC/WETH Uniswap V2 pair — `0xB4e16d0168e52d35CaCD2c6185b44281Ec28C9Dc` |
| **Chain / block / date** | Ethereum mainnet / 14,326,931 / Mar 6, 2022 |
| **Bug class** | Reentrancy — Bacon's `lend()` triggers an ERC-777/ERC-1820 `tokensReceived` callback on the caller *before* the lending accounting is finalised, so the attacker re-enters `lend()` twice to inflate the accounting, then `redeem()`s more than deposited. |

---

## TL;DR

Bacon's pool token (`IBacon`) and USDC are wired through the **ERC-1820 registry**: when USDC is
transferred, a registered `tokensReceived` hook fires on the recipient. The attacker registers itself as
the implementer for the `tokensReceived` interface (`keccak256("AmplyTokensRecipient")`) in its
constructor, then:

1. **Flash-borrows 6.36M USDC** from the USDC/WETH Uniswap pair (`pair.swap(6,360,000,000,000, 0, …, "0x01")`).
2. In the `uniswapV2Call` callback:
   - `usdc.approve(bacon, max)`.
   - `bacon.lend(2,120,000,000,000)` — this transfers USDC into the pool and **fires `tokensReceived`**.
3. **Inside `tokensReceived`** (reentrancy), while the lend accounting is still open, the attacker calls
   `bacon.lend(2,120,000,000,000)` **again** — twice (`count <= 2`). Each lend credits bacon tokens to
   the attacker against the *same* USDC, because the pool's "deposited" balance is read before the
   previous lend's effects settle.
4. `bacon.redeem(bacon.balanceOf(this))` — pulls out far more USDC than the 6.36M flash-borrowed.
5. Repays the flash loan (`amount0/997*1000 + 1e6`) to the pair and keeps the surplus:
   **957,786,585,605 USDC ≈ $957.8K**.

The trace's final `Swap` event shows the pair's accounting reconciled (`amount0In: 6,379,138,412,000`)
and `After exploit, USDC balance of attacker: 957786585605`.

---

## Root cause

A **CEI violation + missing reentrancy guard** on a function that mints pool shares. `lend()` moves USDC
into the pool (interaction) and *during that transfer* the ERC-1820 `tokensReceived` callback hands
control back to the attacker *before* the lend's share-credit is finalised. The attacker uses that
window to call `lend()` again, double-counting the deposit. There is no `nonReentrant` modifier and no
intermediate accounting snapshot that would reject the second lend.

The enabling design choice: integrating an ERC-777/ERC-1820 "hook" token (USDC-via-Amply wrapper) whose
transfer invokes an arbitrary recipient callback, on a share-minting path without reentrancy protection.

---

## Preconditions

- A USDC flash source (Uniswap V2 pair) to supply the initial capital.
- The Bacon pool must use the ERC-1820 callback-bearing transfer on `lend()`.
- No reentrancy guard on `lend`/`redeem`.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant U as USDC/WETH Pair
    participant P as Bacon Pool
    participant T as tokensReceived (ERC-1820 hook)

    A->>U: swap(flash 6.36M USDC)
    U-->>A: 6.36M USDC (→ uniswapV2Call)
    A->>P: lend(2.12M)  → USDC into pool
    P->>T: transfer USDC → tokensReceived(A)
    T->>A: callback (accounting still open)
    A->>P: lend(2.12M) again  ⚠️ re-enter (count 1)
    P->>T: tokensReceived(A)
    A->>P: lend(2.12M) again  ⚠️ (count 2)
    A->>P: redeem(all bacon) → >deposited USDC out
    A->>U: repay flash + fee
    Note over A: keeps +957.8K USDC
```

```mermaid
flowchart TD
    L["bacon.lend(amount)"] --> TR["USDC transfer triggers tokensReceived (ERC-1820)"]
    TR --> RE["attacker re-enters lend() x2<br/>no guard, accounting not finalised"]
    RE --> RD["redeem(all) — extracts more than deposited"]
    RD --> RP["repay flash + fee, keep surplus"]

    style TR fill:#fff3e0,stroke:#ef6c00
    style RE fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style RP fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Add `nonReentrant`** to `lend`, `redeem`, and any share-minting/burning function.
2. **Follow CEI**: credit pool shares *before* transferring USDC in (or snapshot the deposited amount
   before the external call).
3. **Treat any ERC-777/ERC-1820 hook-bearing token as untrusted**; if used, the receiver must not be the
   caller's own hook, or wrap the token.
4. **Accounting invariants** (assets ≥ shares × rate) checked on entry to and exit from every mutating
   function.

---

## Fix

**Credit the deposit to poolLent before minting pool tokens in lend().** `lend()` now works out
the new pool tokens with a view helper, adds the deposit to `poolLent`, and only then calls
`_mint()`. `redeem()`, `borrow()`, `repay()`, the storage layout and the external interface are
unchanged. This is the change Bacon shipped in Pool8, the first verified implementation after the
hack ([Etherscan](https://etherscan.io/address/0xf53f00f844b381963a47fde3325011566870b31f#code)).

```diff
+    /*
+    *   @dev Function getProportionalPoolTokens calculates how many new hc_pool tokens to mint when value is added to the pool based on proportional value
+    *   @param recepient The address of the wallet receiving the newly minted hc_pool tokens
+    *   @param amount The amount to be minted
+    */
+    function getProportionalPoolTokens(uint256 amount) private view returns (uint256) {
+        //check if this is first deposit
+        if (poolLent == 0) {
+            return amount;
+        } else {
+            //Calculate proportional to total value
+            uint256 new_hc_pool = amount.mul(super.totalSupply()).div(poolLent);
+            return new_hc_pool;
+        }
+    }
+
     /**  
     *   @dev Function lend moves assets on the (probably usdc) contract to our own balance
@@
     ) public returns (uint256) {
         //USDC on Ropsten only right now
         IERC20Upgradeable(ERCAddress).transferFrom(msg.sender, address(this), amount);
-        uint256 newTokensMinted = mintProportionalPoolTokens(msg.sender, amount);
+        uint256 newTokensMinted = getProportionalPoolTokens(amount);
         poolLent = poolLent.add(amount);
 
+        super._mint(msg.sender, newTokensMinted, "", "");
+
         return newTokensMinted;
     }
```

**Why it stops the exploit.** The pool token is ERC-777: `_mint()` raises `totalSupply`, then
calls `tokensReceived` on the receiver's ERC-1820 `ERC777TokensRecipient` implementer. In the
original `lend()` that mint ran before `poolLent += amount`, so the `lend()` the attacker re-entered
from the hook was priced at `amount * totalSupply / poolLent` with `totalSupply` already raised and
`poolLent` not. The three 2.12M lends (6.36M in) minted pool tokens that `redeem()` turned into
7,336,924.997605 USDC. With the fix the hook still fires and the attacker still re-enters, but
`poolLent` already includes every earlier deposit, so each lend is priced fairly. Redeeming returns
about 6.36M USDC, less than the 6,379,138.412 USDC the flash swap must repay, so the USDC transfer
to the pair reverts with `ERC20: transfer amount exceeds balance` and the whole attack unwinds. The
pool keeps its 978,497.348951 USDC.

**Provenance.** Bacon published no code post-mortem; the team and
[CertiK](https://www.certik.com/blog/bacon-protocol-incident-anaylsis) name reentrancy in `lend()`.
The logic contract that ran in the exploit (`0x781ad73f…D07D`) is not verified on Etherscan, but
its source is `Pool4.sol` from Bacon's verified Pool8 source set: compiled with solc 0.8.4
(optimizer off) it reproduces the deployed runtime apart from the metadata hash
([build-runtime.py](patch/build-runtime.py) checks this). After the exploit the proxy was upgraded
twice to unverified contracts and then to Pool8, whose `lend()` is the change above. The patch takes
only that change, verbatim; Pool8's other edits (a new `daoAddress` variable and new fee splits in
`borrow()`/`repay()`) do not concern the exploit. Two corrections to the sections above: the hook
does not fire on the USDC transfer (USDC has no hooks) but on the pool's own ERC-777 mint of pool
tokens, and its interface hash `0xb281fc8c…` is `keccak256("ERC777TokensRecipient")`. The verified
`Pool16` source linked at the top is a later implementation (March 2023), not the code that ran.

**Verified with Foundry.** Patched source: [Pool4.sol](patch/src/contracts/PoolCore/Pool4.sol),
built into `patch/runtime/` by [build-runtime.py](patch/build-runtime.py); test:
[Bacon_patch.sol](test/Bacon_patch.sol) (it etches the patched runtime over the logic contract).

```bash
python3 patch/build-runtime.py            # from the PoC folder
_shared/run_poc.sh 2022-03-Bacon_exp -vv  # from the registry root
```

| Test | Result |
|---|---|
| `test_vulnerable_reentrantLendDrainsPool` (control, original code) | PASS: attacker keeps 957,786.585605 USDC; pool USDC 978,497.348951 → 1,572.351346 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; attacker 0 USDC; pool keeps 978,497.348951 USDC, `poolLent` and pool token supply unchanged |
| `test_patched_reentrantLendIsFairlyPriced` (functionality) | PASS: the same three re-entrant lends with 6.36M of own USDC redeem 7,336,924.997605 on the original code and 6,359,998.272116 on the patched code (no gain) |
| `test_patched_lendAndRedeemStillWork` (functionality) | PASS: a 100,000 USDC lend mints `amount * totalSupply / poolLent` tokens, credits `poolLent`, and redeems 99,999.972831 USDC (the unchanged 6-digit price rounding in `redeem()`) |

The Playground on this page has no Patched mode: the logic contract is unverified, so the page has
no source view for it to patch.

---

## How to reproduce

```bash
_shared/run_poc.sh 2022-03-Bacon_exp -vvvvv
```

- RPC: mainnet archive (block 14,326,931). Infura mainnet in `foundry.toml`.
- Result: `[PASS] test()` — `After exploit, USDC balance of attacker: 957786585605` (~$957.8K).

---

*Reference: Bacon protocol reentrancy via ERC-1820 `tokensReceived`, Mar 6 2022 (~$1M).*
