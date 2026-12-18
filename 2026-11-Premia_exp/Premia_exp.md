# Premia — underwriter vaults write collateral into any factory-deployed pool

<!-- non-defihacklabs -->

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/defi/option-settlement
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Arbitrum at block 520,166,284 and `[PASS] testExploit` drains six underwriter vaults. The attacker receives 191.765701446000165594 ETH.

---

## Key info

| | |
|---|---|
| **Loss** | WBTC call vault **3.64410382 WBTC**, WETH call vault **43.472545677315167985 WETH**, ARB call vault **46,215.428616328829808000 ARB**, WBTC put vault **20,215.067131 USDC.e**, WETH put vault **21,333.613826 USDC.e**, ARB put vault **6,930.677768 USDC.e** |
| **Vault implementation** | UnderwriterVault [`0xb539ff8563974d407fd6d717ff2f930e99093d21`](https://arbiscan.io/address/0xb539fF8563974D407Fd6d717ff2f930e99093d21) |
| **Attacker** | [`0xbeba8cefd0d75d747c5ad966dc17c0bb60d84dbd`](https://arbiscan.io/address/0xbeBa8CEfD0D75d747C5AD966Dc17C0Bb60D84dBd) |
| **Attack contract** | [`0x577168c8c6fa937495c3d6961f1d7d734b2d785f`](https://arbiscan.io/address/0x577168C8c6fA937495C3D6961f1d7D734b2d785f) |
| **Attack txs** | setup [`0xe3c263fcae544954367998e48e13112875cfd38a3b9a240e7818bb96313831f5`](https://arbiscan.io/tx/0xe3c263fcae544954367998e48e13112875cfd38a3b9a240e7818bb96313831f5), drain [`0x64602cbbeba5d3c7a5e2cff4f98cc118886fc6051c56fa50458abec2c90441ac`](https://arbiscan.io/tx/0x64602cbbeba5d3c7a5e2cff4f98cc118886fc6051c56fa50458abec2c90441ac), drain [`0xd7e8086df0570c5389ca27eb9bcdff290e810c094155b410a42e5bad2b3244ff`](https://arbiscan.io/tx/0xd7e8086df0570c5389ca27eb9bcdff290e810c094155b410a42e5bad2b3244ff) |
| **Chain / block / date** | Arbitrum / fork block **520,166,284** / 2026-11-01 |

## TL;DR

A Premia underwriter vault sells options and posts the collateral with `IPool.writeFrom`. The only check on the pool is that Premia's factory has deployed a contract for that strike and maturity. The factory will deploy a pool for any key. The pool does not need open interest, liquidity, or a previous trade.

The setup transaction sends 0.01 ETH and creates six empty pools through that factory. The next two transactions flash-borrow from Balancer and buy options from the WBTC, WETH, and ARB call and put vaults. Each vault writes its collateral into the attacker's pool. The pool's fee accounting then pays that collateral back to the attacker. The attacker finishes with 191.765701446000165594 ETH.

## The check

`_getPoolAddress` returns the factory address whenever `isDeployed` is true. `_getQuoteInternal` reverts only when the address is zero. The trade then calls `writeFrom` on that pool.

```solidity
(address pool, bool isDeployed) = IPoolFactory(FACTORY).getPoolAddress(_poolKey);
return isDeployed ? pool : address(0);
```

```solidity
quote.pool = _getPoolAddress(l, args.strike, args.maturity);
if (revertIfPoolNotDeployed && quote.pool == address(0)) revert Vault__OptionPoolNotListed();
```

```solidity
IPool(quote.pool).writeFrom(address(this), msg.sender, size, referrer);
```

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker
    participant F as Pool factory
    participant V as Underwriter vault
    participant P as Empty option pool

    A->>F: deploy six pools for chosen strikes
    A->>V: buy options, flash-borrowed
    V->>V: accept the pool because the factory deployed it
    V->>P: writeFrom, collateral moves in
    P->>A: fee claim pays the collateral back out
```

## Remediation

1. Do not treat "the factory deployed this address" as proof the pool is a market the vault should underwrite.
2. Require a vault-controlled allowlist of pool addresses, or require the pool to have been listed by the vault owner before `writeFrom`.
3. Refuse `writeFrom` into a pool whose short and long supply are both zero and whose only counterparty is the buyer.

## Fix

**Write collateral only into option pools the registry owner listed for the vault.** `UnderwriterVault` gets a `listedPools` allowlist, and `trade()` reverts with the vault's existing `Vault__OptionPoolNotListed` error unless the factory's pool for that strike and maturity is on it. The registry owner manages the list through one new setter, gated by the vault's existing `_revertIfNotRegistryOwner`. The mapping goes at the end of `UnderwriterVaultStorage.Layout`, so the storage layout does not change. The other external functions stay the same, and `getQuote` still quotes any pool.

```diff
         quote.pool = _getPoolAddress(l, args.strike, args.maturity);
 
-        if (revertIfPoolNotDeployed && quote.pool == address(0)) revert Vault__OptionPoolNotListed();
+        if (revertIfPoolNotDeployed && !l.listedPools[quote.pool]) revert Vault__OptionPoolNotListed();
```

```diff
+    event UpdatePoolListing(address indexed pool, bool listed);
+
+    /// @notice Lists or delists an option pool the vault may write collateral into. Only the registry owner.
+    function setPoolListed(address pool, bool listed) external {
+        _revertIfNotRegistryOwner(msg.sender);
+        UnderwriterVaultStorage.layout().listedPools[pool] = listed;
+        emit UpdatePoolListing(pool, listed);
+    }
```

```diff
         mapping(uint256 maturity => mapping(UD60x18 strike => UD60x18)) avgPremium;
+        // Option pools the registry owner has listed for this vault to write into
+        mapping(address pool => bool) listedPools;
     }
```

**Why it stops the exploit.** The attack needs each vault to call `writeFrom` on a pool that the attacker deployed a minute earlier and holds the only liquidity in. The factory still deploys those six pools and still returns their addresses. None of them is listed, so the first `trade()` on the WBTC call vault reverts at the pool check, before `writeFrom` runs. Both drain transactions revert with `Vault__OptionPoolNotListed`, and the Balancer flash loan unwinds. All six vaults keep their balances: 3.76161413 WBTC in the WBTC call vault, 45.360884877040738493 WETH in the WETH call vault, and 21,311.748161 USDC.e in the WBTC put vault. The attacker is out the 0.01 ETH the setup call sent.

**Provenance.** We found no Premia post-mortem and no fix commit. News coverage reports Blockaid's description of the attack ([edgeX summary](https://pro.edgex.exchange/en-US/news/article/premia-vault-exploit-arbitrum-437k-drain)). The attacker created empty option pools, bought options so that the vaults locked collateral in them, and withdrew that collateral as liquidity. The patch is our own and implements remediation item 2 above. The trace also shows how the collateral leaves the pool. In each pool the attacker holds the only LP positions and runs a series of 0.0001-contract wash trades. A large range position then claims fees from the pool, 4.4904 WBTC in the first WBTC pool. That Pool-side LP fee accounting is a separate flaw, and this patch does not change it. The Pool facets have no source view in the Playground. The patch removes the step the vaults control, which is posting depositor collateral into a pool nobody vetted.

**Verified with Foundry.** The patched sources ([patch/src/contracts/vault/strategies/underwriter/UnderwriterVault.sol](patch/src/contracts/vault/strategies/underwriter/UnderwriterVault.sol), [UnderwriterVaultStorage.sol](patch/src/contracts/vault/strategies/underwriter/UnderwriterVaultStorage.sol)) are compiled with the on-chain implementation's exact compiler settings, with the immutables carried over. The result is etched over the implementation that all six vault proxies delegate to ([patch/runtime/](patch/runtime/0xb539ff8563974d407fd6d717ff2f930e99093d21.hex)). [test/Premia_patch.sol](test/Premia_patch.sol) replays the same three calls against both versions:

```bash
_shared/run_poc.sh 2026-11-Premia_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_vaultsDrained` (control, original code) | PASS: WBTC call vault loses 3.64410382 WBTC, WETH call vault 43.472545677315167985 WETH, WBTC put vault 20,215.067131 USDC.e; attacker +191.765701446000165594 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: both drains revert with `Vault__OptionPoolNotListed`; all six vault balances unchanged; attacker spends 0.01 ETH and gains nothing |
| `test_patched_listedPoolStillTrades` (functionality) | PASS: an unlisted pool is refused; only the registry owner can list; once the pool is listed, an honest buyer pays the quoted 0.00312389 WBTC for 0.1 calls, the vault writes 0.1003 WBTC (collateral + protocol fee) into the pool, and the buyer holds 0.1 longs; delisting refuses the next trade |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the pool check in `_getQuoteInternal`, where the WBTC call vault refuses the attacker's pool.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-Premia_exp -vv
```

`testExploit` replays the setup call and both drain calls at their original blocks and timestamps. It asserts each vault's token loss and that the attacker's ETH balance rises.
