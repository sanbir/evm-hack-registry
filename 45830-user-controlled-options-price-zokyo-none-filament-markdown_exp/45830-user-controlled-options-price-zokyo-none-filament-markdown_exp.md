# Filament: a 1 wei option price mints 1e24 tokens and takes the wager pool

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/input-validation/missing`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45830-user-controlled-options-price-zokyo-none-filament-markdown.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 USDC joiner receives 999.999999 USDC. 1,000 USDC joiner receives 0.999999 USDC |
| **Vulnerable contract** | `FlashDuels.joinDuel` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Caller-supplied option price is the divisor of the option mint |

## TL;DR

`joinDuel` checks that the USDC wager is at least `_optionPrice`, then mints `(_amount * 1e18) / _optionPrice`. The caller chooses the price. An honest joiner wagers 1,000 USDC at a price of 1 USDC and receives 1,000e18 option tokens. The attacker wagers 1 USDC at a price of 1 wei and receives 1e24 option tokens. Settlement pays `balance / supply` of the 1,001 USDC pool. The attacker is paid 999.999999 USDC. The honest joiner is paid 0.999999 USDC. A minimum price of 1 USDC reverts the 1 wei price.

## Background

Zokyo, Filament, 21 November 2024, "User Controlled Options Price." The report's arithmetic is `1e6 * 1e18 / 1 = 1e24` option tokens for 1 USDC at a 1 wei price. The same report's settlement pays `(optionTokenBalance * 1e18) / totalSupply`, then `(winnerShare * pool) / 1e18`. Both formulas are in this reduction. USDC has 6 decimals.

## The vulnerable code

```solidity
require(_amount >= _optionPrice, "below price");
require(usdc.transferFrom(msg.sender, address(this), _amount), "usdc");
// @> VULN: the joiner picks _optionPrice, so 1 wei mints _amount * 1e18 tokens
uint256 amountTokenToMint = (_amount * 1e18) / _optionPrice;
// FIX: require(_optionPrice >= MIN_OPTION_PRICE) before this division.
optionToken.mint(msg.sender, amountTokenToMint);
```

## Root cause

The mint divisor is an argument of the same call that pays the wager. The only check is `amount >= price`, which a price of 1 wei always passes.

## Preconditions

- Both joiners use the same duel and the same option index, so they mint the same option token.
- Settlement pays each winner by that token's share of supply.
- The honest price is 1 USDC in base units, 1000000. The honest wager is 1,000 USDC, 1000000000 base units.

## Attack walkthrough

1. The honest wallet joins with price 1000000 and amount 1000000000. The mint is 1,000e18 option tokens.
2. The attacker joins with price 1 and amount 1000000. The mint is 1e24 option tokens.
3. The pool holds 1,001 USDC.
4. The honest share rounds to a payout of 999999 base units, 0.999999 USDC.
5. The attacker is paid 999999999 base units, 999.999999 USDC.
6. Net of the 1 USDC stake, the attacker gained 998999999 base units. One base unit of dust remains in the contract.
7. The control sets a minimum price of 1000000. The price of 1 reverts and the contract takes no USDC.

## Diagrams

```mermaid
flowchart TD
    A["Honest joiner wagers 1000 USDC at a price of 1 USDC"] --> B["Mint is 1000e18 option tokens"]
    B --> C["Attacker wagers 1 USDC at a price of 1 wei"]
    C --> D["VULN amount times 1e18 divided by 1 mints 1e24 option tokens"]
    D --> E["Settlement pays balance over supply of the 1001 USDC pool"]
    E --> F["Attacker receives 999.999999 USDC"]
    F --> G["Honest joiner receives 0.999999 USDC"]
    C --> H["Control minimum price of 1 USDC reverts the 1 wei price"]
```

## Impact

The honest joiner deposited 1,000 USDC and is paid 0.999999 USDC back. The attacker deposited 1 USDC and is paid 999.999999 USDC. The attacker's net gain is 998.999999 USDC, taken from the honest wager. The minimum-price control accepts no deposit from the 1 wei price.

## Remediation

Reject an option price below a floor, or take the price from an admin setter, which is the recommendation in the Zokyo report. Do not let the joiner choose the divisor of their own option mint.

## Fix

**Enforce a fixed 1 USDC floor on the option price in joinDuel.** `joinDuel` now always
requires `_optionPrice >= MIN_OPTION_PRICE`, a protocol constant of 1,000,000 base units
(1 USDC), before it takes the wager. The deployer's `minOptionPrice` is still checked, but it
can only raise the floor. A constant needs no storage slot, so the layout is unchanged, and the
interface is unchanged.

```diff
     uint256 public minOptionPrice;
+    uint256 public constant MIN_OPTION_PRICE = 1_000_000; // FIX: 1 USDC floor, fixed by the protocol
```

```diff
         require(_amount >= _optionPrice, "below price");
-        if (minOptionPrice != 0) {
-            require(_optionPrice >= minOptionPrice, "min price");
-        }
+        // FIX: the floor always applies; the deployer's minOptionPrice can only raise it
+        require(_optionPrice >= MIN_OPTION_PRICE, "min price");
+        require(_optionPrice >= minOptionPrice, "min price");
         require(usdc.transferFrom(msg.sender, address(this), _amount), "usdc");
-        // @> VULN: the joiner picks _optionPrice, so 1 wei mints _amount * 1e18 tokens
+        // _optionPrice >= 1 USDC, so the mint is at most 1e18 option tokens per USDC wagered
         uint256 amountTokenToMint = (_amount * 1e18) / _optionPrice;
-        // FIX: require(_optionPrice >= MIN_OPTION_PRICE) before this division.
         optionToken.mint(msg.sender, amountTokenToMint);
```

**Why it stops the exploit.** The attack needs a tiny divisor: a price of 1 turns a 1 USDC
wager into 1e24 option tokens. In the vulnerable contract the only floor was `minOptionPrice`,
which the PoC's deployment leaves at 0, so it was skipped. With the fix the 1 wei price fails
`_optionPrice >= MIN_OPTION_PRICE` and `joinDuel` reverts with `min price` before any USDC
moves. The revert unwinds the whole `run()`, so no option tokens are minted and nothing is
settled: the attacker keeps its 1 USDC and gains nothing, and the honest joiner keeps its
1,000 USDC. With the floor no joiner can get more than 1e18 option tokens per USDC; choosing a
higher price only lowers the caller's own mint.

**Provenance.** Zokyo's recommendation: "Have a min cap on the option price or let the admin
decide this value in a setter function"
([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-21-Filament.md)).
The report marks the finding Resolved but links no fix commit, and no public Filament
FlashDuels source was found, so the patch follows the recommendation. It uses the minimum cap
as a constant rather than an admin setter: in this PoC the `Exploit` deploys `FlashDuels`, so
an admin-set floor would be set by the attacker. The 1 USDC value is the floor the PoC's own
control test uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45830-user-controlled-options-price-zokyo-none-filament-markdown.sol](patch/src/test/45830-user-controlled-options-price-zokyo-none-filament-markdown.sol);
[test/45830-user-controlled-options-price-zokyo-none-filament-markdown_patch.sol](test/45830-user-controlled-options-price-zokyo-none-filament-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
cd 45830-user-controlled-options-price-zokyo-none-filament-markdown_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_usdc_takes_the_wager_pool` (control, original code) | PASS: attacker paid 999999999 for a 1000000 stake, honest joiner paid 999999 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `min price`; no option tokens, attacker keeps 1000000, honest joiner keeps 1000000000, the duel holds 0 USDC |
| `test_patched_priceJustBelowFloorReverts` | PASS: a price of 999999 also reverts with `min price` |
| `test_patched_joinAndSettleProRata` (functionality) | PASS: 1,000 USDC and 1 USDC joins at the 1 USDC price mint 1,000e18 and 1e18; settlement pays 999999999 and 999999 |
| `test_patched_deployerMinRaisesFloor` (functionality) | PASS: with `minOptionPrice` 2 USDC, price 1 USDC reverts and price 2 USDC mints 2e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `FlashDuels`. "Go to the fix" stops on the floor check that
rejects the attacker's 1 wei price.

## How to reproduce

```bash
cd 45830-user-controlled-options-price-zokyo-none-filament-markdown_exp
forge test -vv
```

`test_exploit_one_usdc_takes_the_wager_pool` asserts the attacker payout of 999999999 and the honest payout of 999999. `test_control_min_price_rejects_one_wei` asserts the 1 wei price reverts and the duel holds no USDC. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45830-user-controlled-options-price-zokyo-none-filament-markdown.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-11-21-Filament.md
