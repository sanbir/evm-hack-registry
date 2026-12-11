# Lien Finance: crafted bond payoff over-valued by the pricer

<!-- source-defihacklabs: https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209 (LienFinance_exp.sol) -->
<!-- defihacklabs-sol: https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LienFinance_exp.sol -->

> **Vulnerability classes:** vuln/logic · vuln/access-control

> **Reproduction:** a self-contained, faithful reconstruction of the incident's core
> bug — local deploy, **no fork** — both gates green (registry `forge test` PASS +
> browser Playground `VERDICT: PASS`). Basis: [DeFiHackLabs PR #1209](https://github.com/SunWeb3Sec/DeFiHackLabs/pull/1209)
> ([`LienFinance_exp.sol`](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LienFinance_exp.sol), the upstream fork replay).

---

## Key info

| | |
|---|---|
| **Loss** | ~542,144 USDC |
| **Chain** | Ethereum |
| **Vulnerable contract** | `0xbd4fd5a3…` (Finding #2026: BondMaker) |
| **Bug class** | Finding #2026: BondMaker |

---

## Root cause

BondMakerCollateralizedEth.registerNewBond is permissionless: anyone can register a bond whose payoff (fnMap) they fully control, with ~no real collateral. GeneralizedDotc then prices the bond via bondPricer.calcPriceAndLeverage(payoff, oraclePrice, ...) - reading Chainlink at its TRUE value (no oracle is moved) - and massively over-values the crafted, near-worthless bond. The attacker mints the overvalued bond for ~free and swaps it through the OTC pool, which pays out 542,144.63 USDC from the LP's standing allowance - draining it.

```solidity
    // @> VULN: permissionless — anyone registers a bond whose payoff (and hence the
```

## Why it's exploitable here

BondMakerCollateralizedEth.registerNewBond is permissionless: anyone can register a bond whose payoff (fnMap) they fully control, with ~no real collateral. GeneralizedDotc then prices the bond via bondPricer.calcPriceAndLeverage(payoff, oraclePrice, ...) - reading Chainlink at its TRUE value (no oracle is moved) - and massively over-values the crafted, near-worthless bond. The attacker mints the overvalued bond for ~free and swaps it through the OTC pool, which pays out 542,144.63 USDC from the LP's standing allowance - draining it.

## Attack path

```mermaid
flowchart TD
  S0["Permissionless crafted-bond registration"]
  S1["Bond bookkeeping"]
  S2["The OTC pricing pool"]
  S3["Exploit setup"]
  S4["Setup: USDC is the drained asset"]
  H["BondMakerCollateralizedEth.registerNewBond is permission"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line:

1. **L78** — Permissionless crafted-bond registration: Root cause: registerNewBond is permissionless - anyone registers a bond whose payoff they fully control, with ~no real collateral.
2. **L86** — Bond bookkeeping: The crafted bond is minted to the attacker and handed to the OTC pool for pricing.
3. **L90** — The OTC pricing pool: The GeneralizedDotc OTC pool prices bonds from their payoff and pays USDC out of the LP's allowance.
4. **L94** — Exploit setup: The reproduction wires the pool, price feed, LP and the crafted bond.
5. **L98** — Setup: USDC is the drained asset: Setup: USDC is the LP asset the pool pays out and the attacker walks away with.
6. **L99** — Setup: the drained LP: Setup: the LP holds USDC and has a standing allowance to the OTC pool.
7. **L102** — Setup: wire the OTC pool: Setup: the pool is bound to the bond maker, the honest price feed, USDC and the LP.

## PoC

Registry (Foundry, local deploy — faithful reconstruction + harm-asserting test):

```bash
cd 2026-07-LienFinance_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the
harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc`
**VERDICT: PASS**).

## Fix

**Only register and mint bonds whose payoff is backed by deposited ETH collateral.**
`registerNewBond` stays permissionless, but it now rejects a bond whose payoff is larger than its
ETH collateral, and `mintBond` now requires that collateral to be deposited for every bond minted.
The storage layout, the other functions and `GeneralizedDotc` are unchanged; `mintBond` becomes
`payable` (same selector).

```diff
     uint256 public nextId;
-
-    // @> VULN: permissionless — anyone registers a bond whose payoff (and hence the
-    // price the pricer will assign it) they fully control, with ~no real collateral.
+    uint256 internal constant PAYOFF_TO_WEI = 1e12; // FIX: payoff units (6-dp ETH, as the pricer reads them) -> wei
+    // FIX: registration stays permissionless, but a bond's payoff must be fully covered
+    // by its ETH collateral, and mintBond locks that collateral for every bond minted.
     function registerNewBond(uint256 pricerValuePerBond, uint256 realCollateralPerBond) external returns (uint256 id) {
+        require(pricerValuePerBond * PAYOFF_TO_WEI <= realCollateralPerBond, "payoff exceeds collateral"); // FIX
         id = ++nextId;
         bonds[id] = Bond({ issuer: msg.sender, pricerValuePerBond: pricerValuePerBond, realCollateralPerBond: realCollateralPerBond });
     }
-    // Minting requires only the (near-zero) real collateral, paid to nobody here.
-    function mintBond(uint256 id, uint256 amount) external {
+    // FIX: no bond supply without backing: the full ETH collateral is deposited on mint.
+    function mintBond(uint256 id, uint256 amount) external payable {
+        require(msg.value == amount * bonds[id].realCollateralPerBond, "collateral not deposited"); // FIX
         bondBalance[id][msg.sender] += amount;
     }
```

**Why it stops the exploit.** The attack registers a payoff of 289,850,628 (6-dp ETH, about
289.85 ETH, which the pool prices at 542,144.63 USDC) with zero collateral, mints it for free and
sells it to the OTC pool. With the fix, `registerNewBond` reverts with `payoff exceeds collateral`,
so `run()` reverts before anything is minted or sold and the LP keeps all 542,144.63 USDC.
Declaring the collateral without paying it fails too: `mintBond` reverts with
`collateral not deposited`. A bond can now only be sold to the pool for the value of the ETH that
backs it.

**Provenance.** Lien Finance published no fix or statement. The
[Verichains analysis](https://blog.verichains.io/p/lien-finance-hack-analysis) (SlowMist reports
the same) traces the loss to two flaws that only drained funds together:
`BondMakerCollateralizedEth.exchangeEquivalentBonds` minted bond tokens without burning equivalent
input bonds (it checked an aggregate exception count instead of matching every bond ID), and
`GeneralizedDotc`'s pricer trusted the payoff of a permissionlessly registered bond group without
checking that its supply was collateralised. Verichains recommends validating registration and
checking prices against the collateral actually held. This reconstruction folds the unbacked mint
into `mintBond` and attributes the root cause to the permissionless registration alone, so the
code fix is ours: it restores both halves of the backing invariant (payoff covered by collateral at
registration, collateral deposited on mint). Registration stays permissionless, as in Lien's
design.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/2026-07-LienFinance.sol](patch/src/test/2026-07-LienFinance.sol);
[test/2026-07-LienFinance_patch.sol](test/2026-07-LienFinance_patch.sol) runs the same `Exploit`
against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_craftedBondPayoff_drainsLpUsdc` (control, original code) | PASS: 542,144.628047 USDC drained from the LP |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `payoff exceeds collateral`; LP keeps 542,144.628604 USDC, attacker gets 0, no bond registered |
| `test_patched_unbackedMintReverts` (crafted payoff with declared but unpaid collateral) | PASS: `mintBond` reverts with `collateral not deposited` |
| `test_patched_backedBondTradesAtFairValue` (honest flow) | PASS: a 1-ETH bond backed by 1 ETH is minted (2 ETH locked for 2 bonds) and sold to the pool for 2 × 1,870.427646 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed BondMaker. "Go to the fix" stops where the exploit's call enters
`registerNewBond`, whose new first statement reverts.

## Sources

- **Basis / upstream PoC:** [DeFiHackLabs PR #1209 — LienFinance_exp.sol](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/src/test/2026-07/LienFinance_exp.sol) (fork replay of the on-chain tx).
- DeFiHackLabs incident collection: [SunWeb3Sec/DeFiHackLabs](https://github.com/SunWeb3Sec/DeFiHackLabs).
