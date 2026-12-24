# Cork Protocol Exploit — The Hook Accepts a Direct Call, So the Router Gives Away 3,761 DS Tokens

> **Vulnerability classes:** vuln/access-control/missing-validation · vuln/logic/missing-check · vuln/logic/price-calculation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile, so this PoC
> was extracted). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_core_CorkConfig.sol](sources/CorkConfig_F0DA89/contracts_core_CorkConfig.sol)
> and [contracts_libraries_PsmLib.sol](sources/CorkConfig_F0DA89/contracts_libraries_PsmLib.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$12M — **3,760.88 wstETH** drained from the live wstETH↔weETH PSM/Vault market |
| **Vulnerable contract** | `CorkHook` — [`0x5287E8915445aee78e10190559D8Dd21E0E9Ea88`](https://etherscan.io/address/0x5287E8915445aee78e10190559D8Dd21E0E9Ea88#code) (`beforeSwap` has no caller check) |
| **Victim contract** | `ModuleCore` proxy (PSM + Liquidity Vault) — [`0xCCd90F6435dd78C4ECCED1FA4db0D7242548a2a9`](https://etherscan.io/address/0xCCd90F6435dd78C4ECCED1FA4db0D7242548a2a9) |
| **Drained market** | wstETH↔weETH market `id = 0x6b1d373b…6a9ea07a` (RA = wstETH) |
| **Attacker EOA** | `0xEA6f30e360192bae715599E15e2F765B49E4da98` |
| **Attacker contract** | `0x9af3dce0813fd7428c47f57a39da2f6dd7c9bb09` (PoC redeploys as `AttackerC`) |
| **Attack tx** | [`0xfd89cdd0be468a564dd525b222b728386d7c6780cf7b2f90d2b54493be09f64d`](https://app.blocksec.com/explorer/tx/eth/0xfd89cdd0be468a564dd525b222b728386d7c6780cf7b2f90d2b54493be09f64d) |
| **Chain / block / date** | Ethereum mainnet / 22,581,020 / May 28, 2025 |
| **Compiler** | Solidity v0.8.26 (PoC built with `via_ir = true`) |
| **Bug class** | Missing caller check on a Uniswap V4 hook, together with a bad price just before expiry |

---

## TL;DR

Cork's Uniswap V4 hook has a function that only Uniswap should call. It didn't check the caller. The attacker called it directly with a false message: "this user has already paid 3,761 DS tokens". Cork's router believed the hook and gave its own DS tokens away. The attacker already had the matching CT tokens, which a second bug had sold them for almost nothing. One CT and one DS together are worth one wstETH, so they took 3,760.88 wstETH, about $12M.

1. The attacker buys **3,760.88 CT for 0.00000298 wstETH** ([output.txt:94](output.txt), [output.txt:137](output.txt)).
2. They create their own market, where the deposit token is the **DS token of the real market**
   ([output.txt:271](output.txt)). This is allowed.
3. They call `CorkHook.beforeSwap()` directly, with false data ([output.txt:802](output.txt)).
4. The router deposits its own **3,761.26 DS** into the attacker's market and sends the receipts to the attacker
   ([output.txt:845-896](output.txt)).
5. They exchange the receipts for the DS tokens ([output.txt:1036-1044](output.txt)).
6. They give 3,760.88 CT and 3,760.88 DS back to the real market and receive **3,760.88 wstETH**
   ([output.txt:1095-1103](output.txt)).

---

## Background — what Cork Protocol does

Cork sells insurance against a loss of value. In this market it was: "will weETH stay close to wstETH?" A user deposits 1 wstETH
and gets two tokens:

| Token | Meaning | Value |
|---|---|---|
| **DS** (Depeg Swap) | the insurance | small if nothing happens |
| **CT** (Cover Token) | the seller of the insurance | almost 1 wstETH if nothing happens |
| **CT + DS** | | **always exactly 1 wstETH** |

Anyone who has both can change them back at any time.

Four contracts are important:

- **`ModuleCore`** keeps the wstETH and creates CT and DS.
- **`CorkHook`** is the exchange for CT, built as a Uniswap V4 hook. Uniswap's `PoolManager` calls `beforeSwap()` on it.
- **`FlashSwapRouter`** sells DS. It keeps a large stock of DS tokens for the liquidity providers.
- **`CorkConfig`** lets everyone create new markets. This is intended.

When somebody buys DS, the router uses a flash swap: router → Uniswap → hook → router (`CorkCall`). In the last step the router
trusts the data that the hook sends.

---

## The vulnerable code

### 1. The hook doesn't check who calls it

```solidity
function beforeSwap(
    address sender,
    PoolKey calldata key,
    IPoolManager.SwapParams calldata params,
    bytes calldata hookData
) external override returns (bytes4, BeforeSwapDelta delta, uint24) {      // ⚠️ no onlyPoolManager
    PoolState storage self = pool[...];
    delta = toBeforeSwapDelta(..., _beforeSwap(self, params, hookData, sender));
```
([CorkHook.sol:365-378](sources/CorkHook_5287E8/lib_Cork-Hook_src_CorkHook.sol#L365-L378))

`sender` and `hookData` are correct only if Uniswap calls the function. Here the attacker wrote them.

### 2. The hook passes the false data on

```solidity
CorkSwapCallback(sender).CorkCall(sender, hookData, paymentAmount, paymentToken, address(poolManager));
```
([CorkHook.sol:544](sources/CorkHook_5287E8/lib_Cork-Hook_src_CorkHook.sol#L544))

### 3. The router trusts the hook

```solidity
// make sure only hook and forwarder can call this function
assert(msg.sender == address(hook) || msg.sender == address(hook.getForwarder()));
assert(sender == address(this));
...
__afterFlashswapBuy(self, callbackData.reserveId, callbackData.dsId, callbackData.caller,
                    callbackData.provided, callbackData.borrowed, ...);   // ⚠️ "provided" is not checked
```
([FlashSwapRouter.sol:740-758](sources/CorkConfig_F0DA89/contracts_core_flash-swaps_FlashSwapRouter.sol#L740-L758))

Both checks pass. The caller is the real hook, and the attacker used the router's address as `sender`.

---

## Root cause — why it was possible

There were two bugs, and the attacker needed both. Cork's
[post-mortem](https://www.cork.tech/blog/post-mortem) names the same two.

**1. Everyone could call `beforeSwap()`.** The attacker sent this message through the hook to the router:

| Field | Value | True? |
|---|---|---|
| Who buys | the attacker | |
| How much DS did they pay (`provided`) | 3,761.26 | **No, they paid nothing** |
| How much is borrowed | 0 | |
| Which market | the attacker's own market | |

The router deposited "the attacker's" 3,761.26 tokens. In reality these were its own DS tokens: in the attacker's market, the
deposit token is the DS token of the real market.

**2. The CT price was almost 0.** Just before a market expires, Cork's formula for the next period gave a completely wrong price.
CT tokens worth thousands of wstETH cost 0.00000298 wstETH.

With only the first bug, the attacker has DS tokens without CT. With only the second bug, they have CT tokens without DS. Only
the pair can be changed into wstETH at once.

### What is not the cause

- **Everyone can create a market.** This is a feature of Cork. The attacker's market was strange, but no money was in it. The fix
  leaves this function open.
- **The attacker's own exchange rate.** In their market the attacker also controlled the exchange rate. The theft doesn't use
  it: tokens go in and come out 1:1 ([output.txt:845](output.txt), [output.txt:1043](output.txt)).
- **`returnRaWithCtDs()`.** It paid 1 wstETH for 1 CT + 1 DS, as it should.

---

## Preconditions

- The router holds many DS tokens.
- The market is close to its expiry, so that CT is cheap.
- About 0.004 wstETH. The attack needs no flash loan.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Buy CT of the real market | 3,760.881 CT for 0.00000298 wstETH | [output.txt:78-137](output.txt) |
| 2 | Deposit a little wstETH to get some DS | 0.004 wstETH | [output.txt:221](output.txt) |
| 3 | Create a market with this DS as its deposit token | | [output.txt:271-443](output.txt) |
| 4 | Add a tiny amount of liquidity there | about 0.002 DS | [output.txt:455](output.txt) |
| 5 | Open a Uniswap session with `unlock()` | | [output.txt:794](output.txt) |
| 6 | **Call `beforeSwap()` directly, with false data** | | [output.txt:802](output.txt) |
| 7 | The router deposits its own DS into the attacker's market | 3,761.257 DS | [output.txt:845-864](output.txt) |
| 8 | The router sends the new CT and DS of this market to the attacker | 3,761.257 of each | [output.txt:889-896](output.txt) |
| 9 | A second direct call closes the open balance in Uniswap | 0.0001 | [output.txt:965](output.txt) |
| 10 | Change the receipts back | 3,761.257 DS of the real market | [output.txt:1036-1044](output.txt) |
| 11 | **Change CT + DS into wstETH** | **3,760.885 wstETH** | [output.txt:1095-1103](output.txt) |

### Profit accounting

The attacker started with about 1 wstETH and ended with **3,761.878 wstETH** ([output.txt:1148](output.txt)). The profit is about
**3,760.88 wstETH**.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant H as CorkHook
    participant R as FlashSwapRouter
    participant N as Attacker's market
    participant M as Real market

    A->>H: buy 3,761 CT for almost nothing
    A->>N: create it, deposit token = DS
    rect rgb(255,235,238)
    A->>H: beforeSwap("attacker paid 3,761 DS")
    H->>R: CorkCall with the same false data
    R->>N: deposit the router's own 3,761 DS
    R-->>A: receipts for 3,761 DS
    end
    A->>N: return the receipts
    N-->>A: 3,761 DS
    A->>M: 3,761 CT + 3,761 DS
    M-->>A: 3,761 wstETH
```

### Two bugs, two halves

```mermaid
flowchart LR
    B1["Wrong price before expiry"] --> CT["3,761 CT<br/>almost free"]
    B2["beforeSwap() without<br/>a caller check"] --> DS["3,761 DS<br/>from the router"]
    CT --> W["3,761 wstETH"]
    DS --> W

    style B1 fill:#fff3e0,stroke:#ef6c00
    style B2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style W fill:#ffcdd2,stroke:#c62828
```

---

## Remediation

1. **Add `onlyPoolManager` to every hook function.** This is the most important rule for Uniswap V4 hooks.
2. **Check payments, don't believe messages.** The router should measure its own token balance before and after, instead of
   trusting `provided`.
3. **Stop trading before expiry, or limit the price.** A price that falls to almost 0 is a sign of a broken formula.
4. **Think about your own tokens as deposit tokens.** If everyone can create markets, somebody will create one with DS or CT
   inside.
5. **Keep the stock of different markets apart.** A trade in one market should never be able to use tokens of another one.

---

## Fix

**Let only the Uniswap V4 PoolManager call `CorkHook.beforeSwap`.** `beforeSwap()` gets the
`onlyPoolManager` modifier that the hook's own `SafeCallback` base already defines (the same check
already guards `unlockCallback()`). That one line is the whole change: no storage, interface or
constructor change, and normal swaps, which always reach the hook through the PoolManager, behave
as before.

```diff
         PoolKey calldata key,
         IPoolManager.SwapParams calldata params,
         bytes calldata hookData
-    ) external override returns (bytes4, BeforeSwapDelta delta, uint24) {
+    ) external override onlyPoolManager returns (bytes4, BeforeSwapDelta delta, uint24) {
         PoolState storage self = pool[toAmmId(Currency.unwrap(key.currency0), Currency.unwrap(key.currency1))];
```

**Why it stops the exploit.** The attacker gets the live market's CT from the AMM, but it still needs
the same amount of the live market's DS for the 1:1 `returnRaWithCtDs`. It got that DS by calling
`CorkHook.beforeSwap()` directly (inside its own PoolManager unlock, `test/Corkprotocol_exp.sol:168-178`)
with forged `hookData`, so the hook called the FlashSwapRouter's `CorkCall`, which deposited the router's
DS reserve into the attacker's proxy market and paid out ~3,761 DS. On the patched hook that call
reverts with `NotPoolManager()`. The exploit ignores the failed call, but the rest of its unlock callback
then fails and is rolled back, so it reaches the final redemption with 3,760.885 CT and only 0.002 DS,
and the DS burn reverts with `ERC20InsufficientBalance`. The attacker's wstETH stays at 0.9966 and
`ModuleCore` keeps all 3,795.356 wstETH.

**Provenance.** Cork's [post-mortem](https://www.cork.tech/blog/post-mortem) names two root causes: the
rollover (HIYA) pricing near expiry, which let the attacker buy ~3,760.88 CT for a few micro-wstETH, and
missing access control in the Cork Hook, which was built on a January 2025 v4-periphery `BaseHook` from
before the upstream change that makes every hook entry point PoolManager-only
([Uniswap/v4-periphery#438](https://github.com/Uniswap/v4-periphery/commit/fc37d17f0ce3)). The CT alone
cannot be redeemed, so this patch fixes the second cause; the CT purchase in the PoC still succeeds on the
patched code. Cork drafted a fix but did not publish it (the public Cork-Hook repository has no commit after
the incident), so the code change is ours: the `onlyPoolManager` modifier, as upstream applies it. The
post-mortem also states that market creation is permissionless by design ("anyone can deploy their own
markets with any parameters"), so the missing `onlyManager` on `CorkConfig.initializeModuleCore` /
`issueNewDs` is intended, and this patch leaves `CorkConfig` unchanged.

**Verified with Foundry.** The patched source ([patch/src/lib/Cork-Hook/src/CorkHook.sol](patch/src/lib/Cork-Hook/src/CorkHook.sol))
is compiled with the on-chain contract's exact compiler settings, immutables carried over, and etched over
the live `CorkHook` at the fork block
([patch/runtime/](patch/runtime/0x5287e8915445aee78e10190559d8dd21e0e9ea88.hex)).
[test/Corkprotocol_patch.sol](test/Corkprotocol_patch.sol) runs the PoC's `AttackerC` against both versions.
Its `setUp()` clears the 1-byte placeholder code that `anvil_state.json` holds at the five addresses the
attack creates (they had no code at the fork block), and it deploys `AttackerC` with `CREATE2`; without
that the attack's `CREATE`s fail with `CreateCollision`. The original `testPoC` fails offline the same way
(`CreateCollision` when it deploys `AttackerC`), with or without the patch test.

```bash
_shared/run_poc.sh 2025-05-Corkprotocol_exp --match-path test/Corkprotocol_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPsm` (control, original code) | PASS: attacker 0.9966 → 3,761.878 wstETH; `ModuleCore` loses 3,760.881 wstETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20InsufficientBalance(attacker, 0.002 DS, 3,760.885 needed)`; attacker stays at 0.9966 wstETH, `ModuleCore` keeps 3,795.356 wstETH |
| `test_patched_directBeforeSwapRejected` (the fixed entry point) | PASS: a direct `beforeSwap()` call from inside a PoolManager unlock reverts with `NotPoolManager()` |
| `test_patched_swapThroughPoolManagerStillWorks` (AMM still works) | PASS: an honest `CorkHook.swap()` buys 1 CT for the quoted 78,925 wei of wstETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same
attack against the fixed hook. "Go to the fix" stops on the `onlyPoolManager` check rejecting the exploit's
direct `beforeSwap()` call.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not whole-compile):

```bash
_shared/run_poc.sh 2025-05-Corkprotocol_exp -vvvvv
```

- `foundry.toml` sets `via_ir = true` (the PoC's deep stack needs it) and uses an **Infura mainnet archive**
  endpoint (fork block `22,581,019`); pruned public RPCs fail with `header not found` / `missing trie node`.
- Result: `[PASS] testPoC()` — attacker wstETH balance goes from `0.9966` to `3,761.88`.

Expected tail:

```
Ran 1 test for test/Corkprotocol_exp.sol:ContractTest
[PASS] testPoC() (gas: 9801968)
Logs:
  before attack: balance of attacker: 0.996592406032878584
  after attack: balance of attacker: 3761.877955370438004964

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 40.68s
```

---

*Reference: SlowMist post-mortem — https://x.com/SlowMist_Team/status/1928100756156194955 (Cork Protocol, Ethereum, ~$12M).*
