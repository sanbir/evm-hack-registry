# EFVault / ENF Exploit — An Upgrade Changed the Order of Variables, and an Old Limit Became the Share Price

> **Vulnerability classes:** vuln/access-control/proxy-storage-collision · vuln/dependency/upgradeable-contract · vuln/arithmetic/decimal-mismatch

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not all compile together, so this one was extracted). The fork is served
> offline from a local `anvil_state.json` (the test's `createSelectFork` points at
> `http://127.0.0.1:8545`); no public RPC is required.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [EFVault](sources/EFVault_80cb73/contracts_core_Vault.sol)
> (logic implementation behind the ENF `TransparentUpgradeableProxy`,
> [sources/TransparentUpgradeableProxy_BDB515](sources/TransparentUpgradeableProxy_BDB515/openzeppelin_contracts_proxy_transparent_TransparentUpgradeableProxy.sol)).

---

## Key info

| | |
|---|---|
| **Loss** | **3,436,919.309773 USDC** (3,436,919,309,773 raw, 6-dec) drained from the ENF USDC vault in a single `redeem()`; tx [`0x1fe5a53405d00ce2f3e15b214c7486c69cbc5bf165cf9596e86f797f62e81914`](https://etherscan.io/tx/0x1fe5a53405d00ce2f3e15b214c7486c69cbc5bf165cf9596e86f797f62e81914) |
| **Vulnerable contract** | `EFVault` (logic) — [`0x80cB73074A6965F60DF59BF8fA3CE398Ffa2702c`](https://etherscan.io/address/0x80cB73074A6965F60DF59BF8fA3CE398Ffa2702c#code); ENF share token = `TransparentUpgradeableProxy` — [`0xBDB515028A6fA6CD1634B5A9651184494aBfD336`](https://etherscan.io/address/0xBDB515028A6fA6CD1634B5A9651184494aBfD336#code) (proxies to `EFVault`) |
| **Victim vault** | ENF USDC vault (asset = USDC `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48`), controller `0xf491AfE5101b2eE8abC1272FA8E2f85d68828396` |
| **Attacker EOA** | [`0x8B5A8333eC272c9Bca1E43F4d009E9B2FAd5EFc9`](https://etherscan.io/address/0x8B5A8333eC272c9Bca1E43F4d009E9B2FAd5EFc9) (the `receiver` of the drain) |
| **Attack tx** | [`0x1fe5a53405d00ce2f3e15b214c7486c69cbc5bf165cf9596e86f797f62e81914`](https://etherscan.io/tx/0x1fe5a53405d00ce2f3e15b214c7486c69cbc5bf165cf9596e86f797f62e81914) |
| **Chain / block / date** | Ethereum mainnet / block **16,696,239** / Feb 27, 2023 |
| **Compiler / optimizer** | `EFVault`: Solidity **v0.8.3**, optimizer **enabled**, **200 runs** ([_meta.json](sources/EFVault_80cb73/_meta.json)); `TransparentUpgradeableProxy`: v0.8.2, optimizer enabled, 200 runs |
| **Bug class** | Storage collision after an upgrade: the new code reads the old deposit limit (`5e12`) as `assetDecimal`, and `redeem()` pays about 5,000,000 times too much |

---

## TL;DR

EFVault keeps USDC for its users and gives them shares. It is an **upgradeable** contract: the owner can replace the code,
but the stored data stays. The data has no names, only positions: slot 204, slot 205 and so on. The new version of
the code had its variables in **another order**. In slot 204 the old code had saved a deposit limit of 5,000,000 USDC. The new
code read the same slot as `assetDecimal`, a factor for the share price. So each share was suddenly worth about five million
times too much.

1. Before the attack, the project switches the proxy to the new code (version 4).
2. The attacker has a tiny number of shares: 676,562 units, worth **0.69 USDC**.
3. They call `redeem(676562)`. The vault calculates a value of **3,440,452.52 USDC** ([output.txt:190](output.txt)).
4. The vault takes this money out of its investments and pays **3,436,919.31 USDC** after a small fee
   ([output.txt:838](output.txt)).

One call was enough. There was no flash loan and no manipulated price.

---

## Background — what EFVault / ENF does

EFVault works like most vaults: you deposit USDC, you get shares (the token ENF), and later you change the shares back with `redeem()` or `withdraw()`.

The address of the token, `0xBDB515…`, is a **proxy**. It stores all data, but it borrows its code from another contract. To
upgrade, the owner gives the proxy the address of new code.

The code finds a variable by its **slot number**. The compiler gives out these numbers in the order in which the variables are
written in the source file. So the new version must keep all old variables in the same order and add new ones only at the end.

| Value in the trace | |
|---|---|
| USDC managed by the vault | 6,880,910.59 ([output.txt:188-189](output.txt)) |
| All shares | 6,765,625,454,275 units ([output.txt:850](output.txt)) |
| Correct value of one share unit | about 1.017 units of USDC (0.000001017 USDC) |

---

## The vulnerable code

### 1. The new version changes the order

```solidity
address public controller;
uint256 private assetDecimal;    // ⚠️ new variable in slot 204, where version 3 had maxDeposit
uint256 public maxWithdraw;      // slot 205, as before
uint256 public maxDeposit;       // ⚠️ slot 206, where version 3 had paused
address public whiteList;
bool public paused;
```
([contracts_core_Vault.sol:26-36](sources/EFVault_80cb73/contracts_core_Vault.sol#L26-L36))

| Slot | Stored value | Version 3 reads it as | Version 4 reads it as |
|---|---|---|---|
| 204 | `5,000,000,000,000` | `maxDeposit` = 5,000,000 USDC | **`assetDecimal`** |
| 205 | `5,000,000,000,000` | `maxWithdraw` | `maxWithdraw` |
| 206 | `0` | `paused` = no | `maxDeposit` = 0 |

### 2. The share price uses the wrong value

```solidity
function assetsPerShare() internal view returns (uint256) {
    return (IController(controller).totalAssets(false) * assetDecimal * 1e18) / totalSupply();
}
```
([contracts_core_Vault.sol:179-181](sources/EFVault_80cb73/contracts_core_Vault.sol#L179-L181))

```solidity
assets = (shares * assetsPerShare()) / 1e24;
```
([contracts_core_Vault.sol:156](sources/EFVault_80cb73/contracts_core_Vault.sol#L156))

The formula is correct if `assetDecimal` is `1e6`, because `1e6 × 1e18 / 1e24 = 1`. With `5e12` the result is **5,000,000 times**
too large.

---

## Root cause — why it was possible

**The upgrade gave old data a new meaning.** Nobody wrote `5e12` into `assetDecimal`. It was already there under another name.

The developers had planned to set `assetDecimal` in `initialize()`. But `initialize()` can run only once in the life of a
proxy, and it had already run for an older version. So the new variable was never set, and the code read what it found in
the slot.

`withdraw()` uses another formula without `assetDecimal` and remained correct. For the attacker this didn't matter: users
choose the function.

### What is not the cause

- **A wrong number at the start.** An older version of this page said that `assetDecimal` was initialized with `5e12` by
  mistake. This can't be true: `initialize()` didn't run for the new version. The storage collision is also the cause that
  [DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs/tree/main/past/2023#20230224---efvault---storage-collision)
  names.
- **The formula itself.** With `1e6` it gives the right result.
- **The small number of shares.** Any owner of shares could have done this.

---

## Preconditions

- The proxy uses the new code. In block 16,695,296 it still had version 3; in the attack block 16,696,239 it had version 4.
- The attacker owns some shares. The test gives them to itself with `deal()`
  ([test/EFVault_exp.sol:30](test/EFVault_exp.sol#L30)).
- The vault has more money than the wrong result: 6.88 million USDC.
- `maxWithdraw` isn't smaller than the wrong result. It was also 5,000,000 USDC, so the 3.44 million passed.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Value | Trace |
|---|---|---:|---|
| 1 | `redeem(676562, exploiter)` | 676,562 share units | [output.txt:58-59](output.txt) |
| 2 | The vault asks for its total USDC | 6,880,910.594692 | [output.txt:188-189](output.txt) |
| 3 | **It calculates the payment with `5e12`** | **3,440,452.523738** | [output.txt:190](output.txt) |
| 4 | It takes the money from its first investment | 2,836,841.397709 | [output.txt:270](output.txt) |
| 5 | It takes the rest from the second one, through Curve | 603,611.126029 | [output.txt:534](output.txt) |
| 6 | USDC that arrive | 3,440,359.669442 | [output.txt:826-827](output.txt) |
| 7 | Fee of 0.1% for the project | −3,440.359669 | [output.txt:828](output.txt) |
| 8 | **Payment to the attacker** | **3,436,919.309773** | [output.txt:838](output.txt) |
| 9 | The vault burns the shares | 676,562 share units | [output.txt:846-847](output.txt) |

The correct payment is `676,562 × 6,880,910,594,692 / 6,765,625,454,275` = 688,090 units = **0.688090 USDC**.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant T as Team
    participant P as ENF proxy (data)
    participant C as Vault code v4
    participant I as Investments
    participant A as Attacker

    Note over P: slot 204 = 5,000,000 USDC, the old deposit limit
    T->>P: upgrade to version 4
    A->>P: redeem(676,562 shares)
    P->>C: run the new code
    rect rgb(255,235,238)
    C->>P: read assetDecimal from slot 204
    P-->>C: 5e12 instead of 1e6
    Note over C: 3,440,452 USDC instead of 0.69 USDC
    end
    C->>I: withdraw 3,440,452 USDC
    I-->>A: 3,436,919 USDC
```

### The same slot, two meanings

```mermaid
flowchart LR
    S["Slot 204<br/>5,000,000,000,000"]
    S --> V3["Version 3: maxDeposit<br/>a limit of 5,000,000 USDC"]
    S --> V4["Version 4: assetDecimal<br/>should be 1,000,000"]
    V4 --> R["redeem() pays<br/>5,000,000 times too much"]

    style V3 fill:#c8e6c9,stroke:#2e7d32
    style V4 fill:#fff3e0,stroke:#ef6c00
    style R fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **`5e12`**: 5,000,000 USDC with 6 decimals, the deposit limit of version 3.
- **5,000,000 times**: `5e12 / 1e6`. It's a coincidence that this number looks like the limit.
- **676,562 shares**: chosen so that the result is large, but smaller than the vault's money and than `maxWithdraw`.
- **`1e18` shares in the test**: `deal()` only makes sure that the test has enough shares. It doesn't change the total number.

---

## Remediation

1. **Never change the order of stored variables.** New variables go to the end. See the Fix section.
2. **Compare the storage layout automatically before every upgrade.** OpenZeppelin's Upgrades plugins do this and would have
   refused this version. `forge inspect <contract> storage-layout` shows the slots.
3. **Give new variables their value in a new function**, for example with `reinitializer(4)`, and call it in the same
   transaction as the upgrade.
4. **Test the upgrade on a copy of the real chain.** Upgrade the proxy there and call `redeem()` once. The mistake is visible
   at once.
5. **Use one formula for `redeem()` and `withdraw()`.** Two formulas can give two different prices.

---

## Fix

**Keep the v3 storage slots and stop reading assetDecimal from a reused slot.** The patched
`EFVault` puts `maxDeposit`, `maxWithdraw` and `paused` back in the slots the previous (v3)
logic used, appends the v4 addition `whiteList` after them, and prices shares in
`assetsPerShare()` with a fixed `1e24` precision instead of a stored `assetDecimal`. Nothing
else changes: same functions, same `initialize()` signature (its `_assetDecimal` argument is
ignored), and every slot keeps the meaning the v3 logic gave it.

```diff
     address public controller;
 
-    uint256 private assetDecimal;
+    uint256 public maxDeposit;
 
     uint256 public maxWithdraw;
 
-    uint256 public maxDeposit;
+    bool public paused;
 
+    // v4 additions go after the v3 slots (maxDeposit, maxWithdraw, paused) so no stored
+    // value changes meaning on upgrade; assetDecimal is no longer stored (see assetsPerShare).
     address public whiteList;
 
-    bool public paused;
-
@@
         asset = _asset;
-        assetDecimal = _assetDecimal;
+        // _assetDecimal is ignored: assetsPerShare() uses a fixed 1e24 precision.
         maxDeposit = type(uint256).max;
@@
     function assetsPerShare() internal view returns (uint256) {
-        return (IController(controller).totalAssets(false) * assetDecimal * 1e18) / totalSupply();
+        return (IController(controller).totalAssets(false) * 1e24) / totalSupply();
     }
```

**Why it stops the exploit.** The `5e12` that `assetsPerShare()` multiplied by was never set
as `assetDecimal`: it is the v3 logic's `maxDeposit` (5,000,000 USDC), left in slot 204 when the
proxy was switched to the v4 logic, which declares `assetDecimal` in that slot. v4 also reads
v3's `paused` slot (206, `false`) as `maxDeposit = 0` and moves `paused` to slot 207. In the
patched logic slot 204 is `maxDeposit` again, and `assetsPerShare()` returns
`totalAssets * 1e24 / totalSupply`, which `redeem()` divides by `1e24`: the same ratio
`withdraw()` and `convertToAssets()` use. The same `redeem(676562, exploiter)` now values the
dust shares at 688,090 raw USDC (0.688090 USDC) instead of 3,440,452,523,738; the exploiter
receives 0.687381 USDC after the 0.1% fee and slippage, and the vault's reported assets go from
6,880,910.594692 to 6,880,909.906602 USDC instead of losing 3.44M.

**Provenance.** DeFiHackLabs files this incident as a storage collision
(<https://github.com/SunWeb3Sec/DeFiHackLabs/tree/main/past/2023#20230224---efvault---storage-collision>).
We confirmed it on-chain: at block 16,695,296 the ENF proxy pointed to the v3 `EFVault` logic
[`0x582010c2…`](https://etherscan.io/address/0x582010c270ef877031e6b16554e51ca5bbda882e#code)
(verified, `version = "3.0"`, slots 204-206 = `maxDeposit`, `maxWithdraw`, `paused`), and at the
attack block 16,696,239 to the v4 logic `0x80cB73…`. The fork state holds `5e12` in both slot
204 and slot 205. So `assetDecimal` was not mis-initialized: v4's `initialize()` cannot run on an already-initialized proxy, and the value came from
v3's `maxDeposit`.
We found no fixed implementation (Etherscan's proxy view still shows `0x80cB73…` as the
implementation), so the code is ours. Appending `assetDecimal` after the v3 slots would leave
it at 0 on this proxy and make `redeem()` pay nothing until the owner sets it; since `redeem()`
divides by `1e24`, its only correct value is `1e6` for any asset, so the patch uses that constant
instead (Remediation item 1).

**Verified with Foundry.** The patched source
([patch/src/contracts/core/Vault.sol](patch/src/contracts/core/Vault.sol)) is compiled with the
on-chain contract's exact compiler settings and etched over the `EFVault` logic at the fork
block ([patch/runtime/](patch/runtime/0x80cb73074a6965f60df59bf8fa3ce398ffa2702c.hex)); the ENF
proxy delegatecalls into it. [test/EFVault_patch.sol](test/EFVault_patch.sol) runs the PoC's
`redeem()` against both versions:

```bash
_shared/run_poc.sh 2023-02-EFVault_exp --match-path test/EFVault_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_redeemDrainsVault` (control, original code) | PASS: exploiter receives 3,436,919.309773 USDC; vault assets 6,880,910.59 → 3,440,454.82 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: exploiter receives 0.687381 USDC (honest value 0.688090); vault assets 6,880,910.594692 → 6,880,909.906602 USDC |
| `test_patched_redeemMatchesWithdraw` (functionality) | PASS: redeeming 1% of the supply pays 68,127.83 USDC (68,057.70 received after fee); `withdraw(68,127.83 USDC)` from the same state burns the same shares (±1 wei) |
| `test_patched_v3SlotsReadBackCorrectly` (layout) | PASS: `maxDeposit()` reads 0 on the vulnerable layout, the v3 5,000,000 USDC cap once patched; `maxWithdraw()` 5,000,000 USDC; `paused()` false |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same `redeem()` against the fixed logic. "Go to the fix" lands on `assetsPerShare()`, where the
share price is now `totalAssets / totalSupply`.

---

## How to reproduce

The PoC runs fully offline via the shared harness, which serves the fork from a local
`anvil_state.json` (the test's `createSelectFork("http://127.0.0.1:8545", 16_696_239)`
points at a local anvil instance, not a public RPC — see
[EFVault_exp.sol:26](test/EFVault_exp.sol#L26)):

```bash
_shared/run_poc.sh 2023-02-EFVault_exp --mt testExploit -vvvvv
```

- RPC: **none required** — the fork is replayed from the bundled `anvil_state.json` at block
  16,696,239.
- Compiler/EVM: Solidity `^0.8.0` with `evm_version = "cancun"`
  ([foundry.toml](foundry.toml)); the EFVault logic was originally compiled with v0.8.3
  (optimizer on, 200 runs — see [_meta.json](sources/EFVault_80cb73/_meta.json)).
- The actual test function is `testExploit()` ([EFVault_exp.sol:29](test/EFVault_exp.sol#L29)),
  hence `--mt testExploit`.

Expected tail ([output.txt:4-9](output.txt) and [output.txt:869-871](output.txt)):

```
Ran 1 test for test/EFVault_exp.sol:ContractTest
[PASS] testExploit() (gas: 2392222)
Logs:
  Ex:  603607939645
  Weth:  0
  Exploiter USDC balance after exploit: 3436919.309773

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 14.65s (13.61s CPU time)

Ran 1 test suite in 15.06s (14.65s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

The `Exploiter USDC balance after exploit: 3436919.309773` line is the drain — 3,436,919.31 USDC
extracted for 676,562 wei of ENF.

---

*Reference: PeckShield alert — https://twitter.com/peckshield/status/1630490333716029440 (Euclid / ENF USDC vault, Ethereum mainnet, ~$3.44M).* Additional analysis: https://twitter.com/drdr_zz/status/1630500170373685248 , https://twitter.com/gbaleeeee/status/1630587522698080257 .
