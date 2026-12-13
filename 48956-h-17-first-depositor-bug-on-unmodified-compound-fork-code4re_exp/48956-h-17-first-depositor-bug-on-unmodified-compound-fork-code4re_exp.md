# Rubicon — First depositor bug on unmodified Compound fork

> **Vulnerability classes:** rounding-direction · direct-drain · frontrun · first-deposit

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt). PoC:
> [test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re_exp.sol](test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker steals victim deposit; market per-underlying is unique so BathHouse market is bricked |
| **Protocol** | Rubicon BathToken / Compound V2 `CToken` fork |
| **Vulnerable code** | `CToken.mintFresh` — `mintTokens = div_(actualMintAmount, exchangeRate)` with no dead-share floor |
| **Bug class** | First-deposit share inflation / rounding to zero |
| **Finding** | Code4rena 2023-04-rubicon · #48956 · H-17 · reporter **fs0c** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.md) |
| **Status** | Acknowledged. Classic Compound/ERC4626 first-depositor pattern. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Fresh CToken has `totalSupply == 0` and `exchangeRate = 2e26`.
2. Attacker mints the minimum (`2e8` underlying → 1 share), then **donates** a large underlying amount to the CToken.
3. Victim deposits `100e18`; inflated rate rounds their `mintTokens` to **0**.
4. Attacker redeems their 1 share and drains the entire cash (including the victim's deposit).
5. Because `BathHouse` allows only one bathToken per underlying, the market cannot be recreated.

---

## The vulnerable code

```solidity
uint mintTokens = div_(actualMintAmount, exchangeRate);
// @> VULN: no dead-share floor; inflated rate → mintTokens rounds to 0
totalSupply = totalSupply + mintTokens;
accountTokens[minter] = accountTokens[minter] + mintTokens;
```

**Fix:** on first mint, mint a dead-share floor to `address(0)` (Uniswap V2 style).

---

## Root cause

Share minting uses pure division against the exchange rate with no minimum liquidity / dead shares. A donation after a 1-wei mint inflates the rate so the next depositor rounds to zero shares while their underlying is still pulled in.

---

## Preconditions

- New CToken/BathToken with `totalSupply == 0`.
- Attacker can mint and transfer underlying to the CToken before the victim deposits.

---

## Attack walkthrough

1. Alice mints `2e8` → 1 cToken.
2. Alice transfers `100e18` underlying directly to the CToken.
3. Bob mints `100e18` → **0** shares.
4. Alice redeems 1 share → receives ~all cash including Bob's deposit.

---

## Diagrams

```mermaid
flowchart TD
    A["Alice mints 2e8 → 1 share"] --> B["Alice donates 100e18 underlying"]
    B --> C["Exchange rate inflated"]
    C --> D["Bob mints 100e18"]
    D --> E{"mintTokens = amount / rate"}
    E --> F["Rounds to 0 shares"]
    F --> G["Alice redeems 1 share"]
    G --> H["Alice drains Bob deposit"]
```

---

## Impact

Direct theft of depositor funds; unique-underlying market in BathHouse becomes unusable without full redeploy.

---

## Taxonomy

- `genome: rounding-direction`, `direct-drain`, `frontrun`, `first-deposit`
- `severity/high` · `sector/lending` · `platform/code4rena`

---

## Fix

**Lock 1000 dead shares on the first mint.** On the first mint, `CToken.mint` sets
`totalSupply` to 1000, credits those shares to `address(0)` and subtracts them from the first
minter's shares, the way Uniswap V2 locks `MINIMUM_LIQUIDITY`. The share formula, the storage
layout and the interface are unchanged.

```diff
         // Compound Exp: mintTokens = actualMintAmount * 1e18 / exchangeRateMantissa
         // (div_ of Exp). With initial 2e26: mint(2e8) → 1 token.
-        // @> VULN: no dead-share floor; when rate is inflated mintTokens rounds to 0
-        uint256 mintTokens = (actualMintAmount * 1e18) / exchangeRateMantissa; // @> VULN
-        // FIX: if (totalSupply == 0) { totalSupply = 1000; accountTokens[address(0)] = 1000; mintTokens -= 1000; }
+        // FIX: the first mint locks a dead-share floor, so the rate cannot be inflated cheaply
+        uint256 mintTokens = (actualMintAmount * 1e18) / exchangeRateMantissa;
+        if (totalSupply == 0) {
+            totalSupply = 1000; // FIX: 1000 dead shares, owned by address(0), never redeemable
+            accountTokens[address(0)] = 1000;
+            mintTokens -= 1000; // FIX: the first minter pays for them (reverts below 1000 shares)
+        }
 
         totalSupply = totalSupply + mintTokens;
         accountTokens[msg.sender] = accountTokens[msg.sender] + mintTokens;
```

**Why it stops the exploit.** The attack needs a market with a single share: Alice mints `2e8`
(1 share at the initial `2e26` rate) and then donates. With the fix the first minter has to pay
for the 1000 dead shares, so Alice's `1 - 1000` underflows and the run reverts with
`Panic(0x11)`. Nothing is minted or donated, and Bob keeps his `100e18`. Minting enough to
cover the floor does not help the attacker either: with 1000 dead shares and 1 share of her
own, a `100e18` donation leaves Bob 1000 shares instead of 0, and almost all of the donation
belongs to the dead shares. In the test below Alice ends with 100.0999 TEST, about 99.9 TEST
less than she started with, and Bob redeems 99.95 of his 100.

**Provenance.** This is the fix recommended in the Code4rena report (H-17, "Recommended
mitigation steps": `totalSupply = 1000; accountTokens[address(0)] = 1000; mintTokens -= 1000;`
in `mintFresh`), applied verbatim to the PoC's reduced `CToken.mint`. Rubicon marked the issue
"sponsor acknowledged" (duplicate
[#1156](https://github.com/code-423n4/2023-04-rubicon-findings/issues/1156)) and linked no fix
commit, so there is no shipped fix to follow.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.sol](patch/src/test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.sol);
[test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re_patch.sol](test/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_firstDepositorInflation` (control, original code) | PASS: Bob gets 0 shares, Alice ends with 300e18, Bob with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; Bob keeps 100e18, Alice 200e18, supply and cash 0 |
| `test_patched_largerFirstMintDoesNotPay` (attacker covers the floor) | PASS: Bob gets 1000 shares; Alice ends with 100.0999 TEST, Bob redeems 99.95 TEST |
| `test_patched_honestDepositsAndRedeemsStillWork` (market still works) | PASS: second depositor mints at the fair `2e26` rate and redeems 10e18 for 10e18; the first pays `2e11` wei for the floor |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `CToken`. "Go to the fix" stops on the subtraction that reverts
Alice's 1-share first mint.

---

## Sources

- [AuditVault finding #48956](https://github.com/Auditware/AuditVault/blob/main/findings/48956-h-17-first-depositor-bug-on-unmodified-compound-fork-code4re.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · `contracts/compound-v2-fork/CToken.sol` L398–L449
