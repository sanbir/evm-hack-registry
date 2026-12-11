# Narwhal vault — share price flips from 1e18 to 6-decimal units

> **Vulnerability classes:** vuln/logic/price-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Narwhal Finance |
| **Finding** | Zokyo 2023-06-09, AuditVault 44679 |
| **Vulnerable code** | `TradingVaultV2.getPricePerFullShare` |
| **Harm** | A borrow against one share pays 1000000 credit. The price converted into the 1e18 unit pays 1000000000000000000. |
| **Chain** | local synthetic |

## TL;DR

`getPricePerFullShare` returns 1e18 when `totalSupply` is zero and `balance * 1e18 / totalSupply` otherwise. One 18-decimal share backed by 1 USDT (1e6 raw) makes that second value 1e6. `borrow` does `shares * price / 1e18`, which is the division that matches a 1e18 price. It pays 1e6 credit instead of 1e18. The control multiplies the raw price by `10**(18 - 6)` before the same division and pays 1e18.

## The vulnerable code

```solidity
function getPricePerFullShare() public view returns (uint256) {
    if (totalSupply == 0) {
        return 1e18;
    }
    // @> VULN: non-zero supply returns a 6-decimal USDT unit, not the 1e18 unit
    return (balance() * 1e18) / totalSupply;
}

function borrow(uint256 shares) external {
    uint256 price = getPricePerFullShare();
    uint256 creditOut = (shares * price) / 1e18;
    credit.transfer(msg.sender, creditOut);
}
```

`balance()` is the USDT balance, 6 decimals. `totalSupply` is the 18-decimal vault share supply.

## Root cause

The zero-supply branch hardcodes an 18-decimal price. The live branch mixes a 6-decimal balance into that same 1e18 scale and stops there. Callers that divide by 1e18, matching the zero-supply unit, are short by `10**12`.

## Preconditions

The vault has already issued one full share, so `totalSupply` is 1e18 and the USDT balance is 1e6. The borrower posts that one share. The vault holds 1e18 of 18-decimal credit, which is what the converted price would release.

## Attack walkthrough

1. The vault is seated with 1e18 shares and 1e6 raw USDT.
2. `getPricePerFullShare` takes the non-zero branch and returns 1e6. Scaling by `10**12` produces the fair 1e18 price.
3. The vault is funded with 1e18 credit.
4. `borrow(1e18)` computes `1e18 * 1e6 / 1e18` and transfers 1e6 credit.
5. `999999999999000000` credit stays in the vault.

The control converts the price with `price * 10**(18 - USDT_DECIMALS)` and the same borrow pays 1e18.

## Diagrams

```mermaid
flowchart TD
    A["One 18-decimal share is backed by 1e6 raw USDT"] --> B["VULN: getPricePerFullShare returns 1e6"]
    B --> C["Fair unit is 1e6 times 10 to the 12th, which is 1e18"]
    C --> D["borrow divides shares times price by 1e18"]
    D --> E["Borrower is paid 1000000 credit"]
    E --> F["999999999999000000 credit stays in the vault"]
```

## Impact

The borrower receives 1000000 credit instead of 1000000000000000000. The difference stays in the vault. Any mint or borrow that treats the live price as the 1e18 unit used at zero supply is short by the same 12 decimal places.

## Remediation

Return one unit from both branches. For the 1e18 unit, scale the live price by `10**(18 - USDT.decimals())` before callers divide by 1e18. For a 6-decimal unit, return `10**USDT.decimals()` when supply is zero.

## Fix

**Return the share price in the 1e18 unit in both branches.** The non-zero-supply branch of
`getPricePerFullShare` multiplies the 6-decimal USDT balance by `10 ** (18 - USDT_DECIMALS)`
before dividing by `totalSupply`. That is the only change: the zero-supply branch, `borrow`, the
storage layout and the interface are as before.

```diff
         if (totalSupply == 0) {
             return 1e18;
         }
-        // @> VULN: non-zero supply returns a 6-decimal USDT unit, not the 1e18 unit
-        return (balance() * 1e18) / totalSupply;
+        // FIX: scale the 6-decimal USDT balance up so both branches return the 1e18 unit
+        return (balance() * (10 ** (18 - USDT_DECIMALS)) * 1e18) / totalSupply;
     }
```

**Why it stops the exploit.** The harm is the unit flip: one 18-decimal share backed by 1e6 raw
USDT was priced 1e6, so `borrow`'s `shares * price / 1e18` paid 1e6 credit instead of 1e18. With
the fix the same state is priced `1e6 * 1e12 * 1e18 / 1e18 = 1e18`, the unit the empty vault
already returns. The run's check that it got the 6-decimal price (`require(price == WRONG_PRICE)`)
reverts with `price` and the whole run is rolled back: no credit is minted or borrowed. On the
same state after the revert, a borrow against one share pays the full 1e18 credit and leaves 0 in
the vault.

**Provenance.** Zokyo's recommendation: one unit in both branches, "either units of 1e18 in both
cases or 1e6 in both cases". The report's last sample code takes the 1e6 option (return
`10**USDT.decimals()` at zero supply) and marks the finding resolved in commit 6d90f9f, which is
not public; no Narwhal repository was found. This PoC's consumer, `borrow`, divides by 1e18 and
pays an 18-decimal credit, so the patch takes the 1e18 option: one line at the root cause makes
the price right for that caller, whereas the 1e6 option would also need `borrow` rewritten. The
PoC's own control contract `TradingVaultV2Fixed` (which converts the price in `borrow` instead) is
left unchanged in the patched copy and is not used by the patch test.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha.sol](patch/src/test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha.sol);
[test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha_patch.sol](test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrow_uses_six_decimal_price` (control, original code) | PASS: price 1e6, borrow pays 1e6, 999999999999000000 credit left in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `price`; nothing borrowed; on the same state the price is 1e18 and one share borrows 1e18 credit |
| `test_patched_priceUnitConsistentAcrossBranches` (functionality) | PASS: 1e18 at zero supply and at 1 USDT per share; 1.5e18 for 3 USDT over 2 shares; 0.25e18 for 1 USDT over 4 shares |
| `test_patched_borrowPaysBackingValue` (functionality) | PASS: half a share at 1.5 USDT per share borrows 0.75e18 credit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on the return that now scales the USDT
balance into the 1e18 unit.

## How to reproduce

```bash
cd 44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2023-06-09-Narwhal Finance.md
- Vulnerable function: `TradingVaultV2.getPricePerFullShare`
