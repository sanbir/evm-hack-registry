# Ribbon Finance MarginPool — corrupted oToken expiry prices via pricer proxy takeover

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/access-control/broken-logic · vuln/logic/incorrect-calculation · vuln/dependency/upgradeable-contract
>
> **Reproduction:** offline via [`_shared/run_poc.sh 2025-12-RibbonMarginPool_exp -vvvvv`](.) · see [`output.txt`](output.txt)

## Key info

| Field | Value |
|-------|--------|
| **Loss** | ~$2.7M |
| **Vulnerable contract** | MarginPool `0x3c212A044760DE5a529B3Ba59363ddeCcc2210bE` · Oracle `0xb5711dAeC960c9487d95bA327c570a7cCE4982c0` · pricer proxies (e.g. stETH `0xa4aC089B…`) |
| **Attacker EOA** | `0x657CDEfc7ef8b459b519dEFc8BED2A67d3cC1aAb` |
| **Attack contract** | `0x4BFD5C65082171DF83fD0fBBe54aa74909529b2c` |
| **Attack txs** | setup `0xb73e4594…` · redeem `0x16eded25…` |
| **Chain · block · date** | Ethereum · 23995263 (setup@23995254) · 2025-12-14 |
| **Bug class** | Pricer ownership/upgrade path → wrong-scale `setExpiryPrice` → OTM call redeem as ITM |

## TL;DR

Legacy Ribbon/Opyn-style MarginPool held collateral for cash-secured call oTokens that expired OTM. The attacker temporarily took ownership of multiple asset **pricer proxies** through an ownership registry (`transferOwnership(proxy, newOwner)`), upgraded the implementation, and called `Oracle.setExpiryPrice` with prices scaled ~×1e7 above the correct 1e8-USD convention. Settlement then treated OTM calls as deeply ITM; redeeming a fraction of the long oTokens drained ~299 WETH + 343 wstETH + 178k USDC + 2.55 WBTC from the MarginPool in the first redeem wave (~$2.7M total campaign).

## Background

Ribbon’s options stack used Opyn Gamma modules: Controller, MarginPool, Oracle, and per-asset pricers. After expiry, long oToken holders call `Controller.operate(Redeem)` and receive collateral based on `getExpiryPrice`. Pricers alone may call `setExpiryPrice` once the locking period ends.

## The vulnerable code

Oracle enforces caller == `assetPricer[asset]`:

```solidity
function setExpiryPrice(address _asset, uint256 _expiryTimestamp, uint256 _price) external {
    require(msg.sender == assetPricer[_asset], "Oracle: caller is not authorized to set expiry price");
    // ...
    storedPrice[_asset][_expiryTimestamp] = Price(_price, now);
}
```

Pricers were upgradeable proxies whose owner was a registry at `0x9d7b3586…` exposing `transferOwnership(address proxy, address newOwner)`. The attack path (trace of setup tx):

1. `transferOwnership(pricer, attackerTool)` via registry  
2. `setImplementation(malicious)` on pricer  
3. Malicious impl → `Oracle.setExpiryPrice(asset, expiry, inflatedPrice)`  
4. Restore impl + ownership  

Example corrupted prices (expiry 1765526400):

| Asset | Live `getPrice` (1e8 USD) | Stored expiry price |
|-------|---------------------------|---------------------|
| stETH | ~3.246e11 ($3246) | ~3.246e18 (×1e7) |
| AAVE  | ~2.044e10 | ~2.044e17 |
| LINK  | ~1.406e9 | ~1.406e16 |

## Root cause

1. **Centralized pricer ownership / upgradeability** with a registry function that could reassign ownership of live pricers used for settlement.  
2. **No validation** that expiry prices match live oracle scale (1e8 USD) or stay within a band of spot.  
3. Settlement math trusts finalized expiry prices fully → incorrect ITM payouts from MarginPool.

## Preconditions

- oTokens at/after expiry with dispute period over (or treated finalized).  
- Attacker holds long oTokens (full supply of several 12DEC25 series).  
- Ability to exercise pricer ownership transfer + upgrade (registry path).  
- MarginPool still holds residual collateral for those series.

## Attack walkthrough

1. **Setup** (`0xb73e45…`, block 23995254): for stETH/AAVE/LINK/PAXG pricers — own → upgrade → `setExpiryPrice` inflated → restore.  
2. **Redeem** (`0x16eded…`, block 23995264): burn partial oToken amounts (pool-limited), receive nearly full collateral notional.  
3. Swap collateral to WETH and exit.

PoC (`test/RibbonMarginPool_exp.sol`) forks at 23995263 and replays Controller redeems with historical burn sizes:

| Asset gained | Amount |
|--------------|--------|
| WETH | 299.48 |
| wstETH | 343.88 |
| USDC | 178,073.78 |
| WBTC | 2.55 |

## Diagrams

```mermaid
sequenceDiagram
  participant Att as Attacker
  participant Reg as PricerOwnerRegistry
  participant P as PricerProxy
  participant O as Oracle
  participant C as Controller
  participant MP as MarginPool

  Att->>Reg: transferOwnership(pricer, tool)
  Att->>P: setImplementation(malicious)
  Att->>P: setExpiryPrice path
  P->>O: setExpiryPrice(asset, expiry, price x1e7)
  Att->>P: restore impl + owner
  Att->>C: operate(Redeem oTokens)
  C->>O: getExpiryPrice (inflated)
  C->>MP: transferToUser(collateral)
  MP-->>Att: WETH/wstETH/USDC/WBTC
```

## Remediation

- Remove or hard-guard pricer ownership transfer; use immutable or multisig+timelock with no silent upgrade.  
- Bound `setExpiryPrice` vs live Chainlink/TWAP (max deviation).  
- Scale/unit asserts (must be 1e8 USD).  
- Dispute period + independent disputer monitoring before finalization.  
- Drain residual MarginPool liquidity for deprecated series; wind down legacy controllers.

## Fix

**Reject expiry prices above the 1e8-USD scale cap.** `setExpiryPrice`, `disputeExpiryPrice`, and `getExpiryPrice` now revert when a non-stable price is above `1e15` ($10,000,000 per token at the 1e8-USD scale this calculator settles). Storage layout and the external interface are unchanged. Stable assets, which return `stablePrice` before this check, are unchanged.

```diff
         require(storedPrice[_asset][_expiryTimestamp].timestamp == 0, "Oracle: dispute period started");
+        _requireSaneExpiryPrice(_price);

         storedPrice[_asset][_expiryTimestamp] = Price(_price, now);
```

```diff
             price = storedPrice[_asset][_expiryTimestamp].price;
             isFinalized = isDisputePeriodOver(_asset, _expiryTimestamp);
+            // Stored rows are not re-checked at submission. Reject a value off the 1e8-USD scale.
+            if (price != 0) require(price <= MAX_EXPIRY_PRICE, "Oracle: expiry price scale");
```

```diff
+    /// @dev 1e8-USD quotes. 1e15 is $10,000,000 per whole token.
+    uint256 private constant MAX_EXPIRY_PRICE = 1e15;
+
+    function _requireSaneExpiryPrice(uint256 _price) internal pure {
+        require(_price != 0 && _price <= MAX_EXPIRY_PRICE, "Oracle: expiry price scale");
+    }
```

`disputeExpiryPrice` calls the same helper before it overwrites a stored price.

**Why it stops the exploit.** The fork is after the pricer takeover, so `Controller.operate` only redeems. The stETH underlying's stored expiry price is `3246150150930000000` — the 1e8 quote `324615015093` multiplied by `1e7`. AAVE, LINK, and PAXG are the same shape (`204412093010000000`, `14063306110000000`, `4285667948900000000`). `getExpiryPrice` hits the new require on the first of those reads and reverts with `Oracle: expiry price scale`. The redeem does not burn oTokens and does not call `MarginPool.transferToUser`. Attacker and pool balances of WETH, wstETH, USDC, and WBTC stay where they were. On the unpatched oracle the same call pays 299.482306493103641988 WETH, 343.878486565842196148 wstETH, 178073.779430 USDC, and 2.54987513 WBTC.

**Provenance.** No Ribbon or Aevo fix commit or patched Oracle redeploy turned up (CertiK alert, Halborn's December 2025 write-up, The Block). The ownership-registry call is not what this PoC runs. A band against the live pricer cannot be executed in this fork either: `Oracle.getPrice` on stETH calls pricer `0xa4ac089b972206021eceb50a494d60b1c74e534e`, and that address has no code in the dump. The cap is the scale check. `1e15` is above every honest finalized quote read here (WETH `325067723600`, wstETH `397085921975`, WBTC `9244049156800`, USDC `100000000`) and below every poisoned underlying (LINK is the smallest, at `14063306110000000`). A quote under the cap can still be economically wrong; this blocks the ×1e7 quotes this redemption uses.

**Verified with Foundry.** The patched Oracle source is under [patch/src](patch/src), compiled with the on-chain compiler settings (solc 0.6.10, optimizer 200 runs, evm default; bytecode matched) and etched from [patch/runtime/0xb5711daec960c9487d95ba327c570a7cce4982c0.hex](patch/runtime/0xb5711daec960c9487d95ba327c570a7cce4982c0.hex). [test/RibbonMarginPool_patch.sol](test/RibbonMarginPool_patch.sol) runs the historical redeem against both versions:

```bash
cd ~/RustroverProjects/audits/evm-hack-registry
_shared/run_poc.sh 2025-12-RibbonMarginPool_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_redeemDrainsPool` (control, original code) | PASS: attacker gains 299.482306493103641988 WETH, 343.878486565842196148 wstETH, 178073.779430 USDC, 2.54987513 WBTC, all from MarginPool |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `operate` reverts `Oracle: expiry price scale`; attacker and pool balances unchanged |
| `test_patched_saneExpiryPriceAccepted` (honest quotes) | PASS: WETH expiry `325067723600` and WBTC expiry `9244049156800` still read; a pricer can store `324615015093`; submitting that value ×1e7 reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same redeem against the fixed `getExpiryPrice`. "Go to the fix" lands on the `1e15` require. The walkthrough follows the redeem until that require reverts.

## How to reproduce

```bash
cd ~/RustroverProjects/audits/evm-hack-registry
_shared/run_poc.sh 2025-12-RibbonMarginPool_exp -vvvvv
```

*Reference: https://x.com/CertiKAlert/status/2000017101080379662*
