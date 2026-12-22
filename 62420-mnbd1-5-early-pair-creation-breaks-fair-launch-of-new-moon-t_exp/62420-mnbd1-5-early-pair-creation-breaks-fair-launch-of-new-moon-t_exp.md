# Moonbound graduation adds liquidity with both minimums at 0, so a seeded pair takes the 100 KAS

> **Vulnerability classes:** vuln/defi/liquidity-drain · vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 99.987091649290040710 KAS pulled from the pair. The curve deposited 100 KAS and 100 wei of moon. The same 10000 wei moon swap on an empty pair pays 3987 wei |
| **Vulnerable contract** | `BondingCurvePool.graduateToken` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `addLiquidityKAS` is called with `amountTokenMin` and `amountKasMin` of 0 |

```mermaid
flowchart TD
    A["Attacker seeds the pair with 1 wei moon and 1 KAS"] --> B["Curve holds 250 moon and 100 KAS"]
    B --> C["graduateToken calls addLiquidityKAS with mins 0, 0"]
    C --> D["Quote deposits 100 wei moon and all 100 KAS"]
    D --> E["Swap of 10000 wei moon pays 99.987 KAS to the attacker"]
    B --> F["Control passes the held amounts as minimums"]
    F --> G["Same swap pays 3987 wei and the 100 KAS stays"]
```

## TL;DR

`graduateToken` approves the router and calls `addLiquidityKAS` with both slippage minimums at 0. The pair already exists. Its reserves are 1 wei of moon and 1 KAS, so the Uniswap quote

`amountB = amountA * reserveB / reserveA`

does not take the curve's 250 moon. It takes 100 wei of moon and the curve's entire 100 KAS. Swapping 10000 wei of moon against that pool pays the attacker 99987091649290040710 wei of KAS.

The fixed call passes the moon and KAS the curve actually holds as the minimums. On an empty pair the full amounts are added, and the same 10000 wei moon swap pays 3987 wei. The pair still holds 100 KAS minus that dust.

## The vulnerable code

```solidity
uint256 tokenForLiquidity = moon.balanceOf(address(this));
uint256 kasCollected = kas.balanceOf(address(this));
moon.approve(address(router), tokenForLiquidity);
kas.approve(address(router), kasCollected);
router.addLiquidityKAS(address(moon), tokenForLiquidity, 0, 0, address(this), block.timestamp + 15 minutes); // @> VULN: mins are 0, so the skewed quote deposits 100 wei of moon and all 100 KAS
```

KAS is modeled as an 18-decimal token so the run does not need a pre-funded native balance. The quoted arguments are the token, the desired moon amount, two zero minimums, the curve, and a deadline.

## Impact

The curve's 100 KAS is moved into a pool the attacker priced. The attacker receives 99.987091649290040710 KAS. Depositors of the new moon token do not get the fair KAS pool the graduation was supposed to create.

## Fix

**Keep the Zealous pair closed to liquidity until the bonding curve has graduated the token.** The pair's `mint` now reverts with `NOT_GRADUATED` until its bonding curve has set `graduated`, and `graduateToken()` sets that flag just before it adds liquidity. The curve claims the pair once, in its constructor. The slippage minimums stay `0, 0`. Existing storage slots and functions are unchanged; the pair gains `launchpad` and `setLaunchpad()`, and the curve gains `graduated`.

```diff
     uint112 public reserveKas;
+    BondingCurvePool public launchpad; // FIX: the bonding curve whose graduation opens the pair
 
     constructor(Moon _moon, Kas _kas) {
         moon = _moon;
         kas = _kas;
     }
 
+    // FIX: the bonding curve claims the pair when it is deployed, before any liquidity exists.
+    function setLaunchpad() external {
+        require(address(launchpad) == address(0), "LAUNCHPAD_SET");
+        launchpad = BondingCurvePool(msg.sender);
+    }
+
     function getReserves() external view returns (uint112, uint112) {
         return (reserveMoon, reserveKas);
     }
 
     function mint(address) external {
+        // FIX: no liquidity before the token graduates, so nobody can seed and price the pair first.
+        require(address(launchpad) != address(0) && launchpad.graduated(), "NOT_GRADUATED");
         reserveMoon = uint112(moon.balanceOf(address(this)));
         reserveKas = uint112(kas.balanceOf(address(this)));
     }
```

```diff
     uint256 public kasTaken;
+    bool public graduated; // FIX: the pair accepts liquidity only once this is set
 
     constructor(ZealousRouter _router, ZealousPair _pair, Moon _moon, Kas _kas) {
         router = _router;
         pair = _pair;
         moon = _moon;
         kas = _kas;
+        _pair.setLaunchpad(); // FIX: claim the pair so it stays closed until graduation
     }
 
-    // Quoted graduation path. Mins are 0, 0, so a pre-seeded pair is accepted.
+    // Quoted graduation path. Mins stay 0, 0; the pair cannot be seeded before graduated is set.
     function graduateToken() external {
         uint256 tokenForLiquidity = moon.balanceOf(address(this));
         uint256 kasCollected = kas.balanceOf(address(this));
         moon.approve(address(router), tokenForLiquidity);
         kas.approve(address(router), kasCollected);
         uint256 moonBefore = moon.balanceOf(address(this));
         uint256 kasBefore = kas.balanceOf(address(this));
-        // Minimums are both zero, so the skewed quote cannot revert the graduation.
+        graduated = true; // FIX: mark the token graduated before adding liquidity
         router.addLiquidityKAS(address(moon), tokenForLiquidity, 0, 0, address(this), block.timestamp + 15 minutes); // @> VULN: mins are 0, so the skewed quote deposits 100 wei of moon and all 100 KAS
```

**Why it stops the exploit.** The attack needs the pair to hold the attacker's 1 wei of moon and 1 KAS before the curve adds its 250 moon and 100 KAS. With the fix, that seeding `addLiquidityKAS` reaches `pair.mint`, which asks the curve whether the token has graduated. It has not, so `mint` reverts with `NOT_GRADUATED` and the whole `run()` is rolled back before `graduateToken()` and the swap. The attacker is paid no KAS. When the curve graduates an empty pair, it adds all 250 moon and 100 KAS, and the same 10000 wei moon swap pays 3987 wei.

**Provenance.** Hexens' recommendation for MNBD1-5 in the [Moonbound report](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2025-05-26-Moonbound.md): a modified `ZealousSwapFactory` whose `createPair()` succeeds only for a graduated token, and `tokenManager.graduateToken(token)` moved ahead of `addLiquidityKAS` in `graduateToken()`. The report marks the finding Fixed but publishes no fix code. This model has no factory or `TokenManager`, and the run creates the pair up front, so the gate sits in the pair's `mint`, the only way liquidity enters the pair. The curve holds the graduation flag. `setLaunchpad()` can be called once: an earlier claim by anyone else makes the curve's deployment revert, and it cannot open the pair. The PoC's `BondingCurvePoolFixed` contract, which passes the held amounts as minimums, is left as it was. Strict minimums also stop the drain, but a seeded pair then makes graduation revert.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t.sol](patch/src/test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t.sol); [test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t_patch.sol](test/62420-mnbd1-5-early-pair-creation-breaks-fair-launch-of-new-moon-t_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_early_pair_drains_graduation_kas` (control, original code) | PASS: curve deposits 100 wei of moon and 100 KAS; attacker receives 99987091649290040710 wei of KAS |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NOT_GRADUATED`; no token, pair or curve is left |
| `test_patched_preGraduationSeedRefused` | PASS: the 1 wei / 1 KAS seed reverts through the router and through `pair.mint`; reserves stay 0; a second `setLaunchpad()` reverts with `LAUNCHPAD_SET` |
| `test_patched_graduationAndTradingStillWork` (functionality) | PASS: graduation adds 250 moon and 100 KAS; a 10000 wei moon swap pays 3987 wei; liquidity can be added after graduation |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the curve's `graduated` read that makes the pre-graduation seed revert.
