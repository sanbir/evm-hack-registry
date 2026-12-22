# Pike: a donated balance makes the next deposit mint zero pTokens

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/arithmetic/rounding

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The victim deposits 5,000 and receives 0 pTokens. The attacker's 1 pToken redeems that 5,000 |
| **Vulnerable contract** | `PTokenModule.deposit` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | exchangeRate uses donated cash, and the mint rounds down to 0 pTokens |

## TL;DR

deposit prices pTokens as amount * 1e18 / exchangeRate, and exchangeRate is getCash() * 1e18 / totalSupply. The attacker deposits 1 wei, receives 1 pToken, and transfers 5,000 underlying directly into the module. The rate becomes (1 + 5,000) * 1e18. The victim deposits 5,000 and the division rounds to 0 pTokens. The tokens still move in. Redeeming the 1 pToken returns all cash, including the victim's 5,000. Profit is 5,000. The control reverts a zero pToken mint, so the victim keeps 5,000.

## Background

MixBytes' Pike review for NUTS Finance, opened 24 January 2025. PTokenModule.deposit computes the exchange rate from getCash before it accounts for a direct token transfer. A 1 wei first deposit plus a donation inflates getCash while totalSupply stays 1. The next depositor can be rounded to 0 pTokens and the attacker then redeems the single pToken for the whole cash balance. The report calls this critical. The recommended fix is a dead-share mint plus a check that the minted amount is greater than 0.

## The vulnerable code

```solidity
uint256 rate = exchangeRate();
token.transferFrom(msg.sender, address(this), amount);
// @> VULN: integer division at the inflated exchange rate mints 0 pTokens
minted = amount * 1e18 / rate;
```

## Root cause

getCash counts every token held by the module, including a plain transfer. totalSupply does not. Dividing a later deposit by that rate rounds away the entire deposit when the donation is at least as large as the deposit.

## Preconditions

- The module can be opened with a 1 wei deposit that mints 1 pToken.
- Underlying can be transferred in without calling deposit.
- deposit does not require the minted pToken amount to be greater than 0.

## Attack walkthrough

1. Deposit 1 wei. Receive 1 pToken. Cash is 1 wei.
2. Transfer 5,000 into the module. The exchange rate is (5,000 + 1 wei) * 1e18.
3. The victim deposits 5,000. Minted pTokens are 5,000e18 / (5,000e18 + 1) = 0.
4. Supply is still 1. Redeeming it pays 10,000 plus 1 wei.
5. The attacker started with 5,000 plus 1 wei and ends with 10,000 plus 1 wei. Profit is 5,000.
6. The control reverts the victim deposit. Redeeming the 1 pToken returns only the 5,000 donation.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 1 wei and receive 1 pToken"] --> B["Transfer 5000 underlying into the module"]
    B --> C["Exchange rate is about 5000 underlying per pToken"]
    C --> D["Victim deposits 5000"]
    D --> E["VULN mints 0 pTokens"]
    E --> F["1 pToken redeems the whole cash balance"]
    F --> G["Profit is the victim 5000"]
    D --> H["Control reverts a 0 pToken mint and the victim keeps 5000"]
```

## Impact

The victim deposits 5,000 underlying and receives 0 pTokens. The attacker redeems 1 pToken and takes that 5,000, on top of receiving their donation back. The module's cash ends at 0. The control keeps the victim's 5,000 in the victim's wallet.

## Remediation

Require the minted pToken amount to be greater than 0, and mint dead shares on the first deposit so a 1 wei position cannot set the rate. The control uses the nonzero check.

## Fix

**Lock 1000 dead pTokens on the first mint and reject deposits that mint zero.** The first
`deposit` adds `MINIMUM_DEAD_SHARES` (1000) to `totalSupply` without crediting anyone and gives
the depositor `amount - 1000`; every deposit must then mint a positive pToken amount. Storage
layout and interface are unchanged (the new value is a constant). This is the fix Pike shipped
([pike-local-markets 8eec330](https://github.com/nutsfinance/pike-local-markets/commit/8eec330761fce3ea3908820ad266901fddf39839)).

```diff
     mapping(address => uint256) public balanceOf;
+    uint256 public constant MINIMUM_DEAD_SHARES = 1000; // FIX: as in Pike's PTokenStorage
 ...
         if (supplyBefore == 0) {
-            minted = amount;
+            // FIX: the first mint locks MINIMUM_DEAD_SHARES in totalSupply, owned by no one
+            totalSupply = MINIMUM_DEAD_SHARES;
+            minted = amount - MINIMUM_DEAD_SHARES;
         } else {
-            // @> VULN: integer division at the inflated exchange rate mints 0 pTokens
+            // rounds down; the require below rejects a deposit that would mint 0 pTokens
             minted = amount * 1e18 / rate;
         }
+        require(minted != 0, "zero pTokens"); // FIX: every deposit must mint a positive pToken amount
         totalSupply += minted;
         balanceOf[msg.sender] += minted;
```

**Why it stops the exploit.** The attack opens the module with a 1 wei deposit so that it owns
the whole supply. With the fix, 1 wei minus the 1000 dead pTokens underflows: `deposit(1)`
reverts with `Panic(0x11)` and `run()` is rolled back, so the victim keeps its 5,000 and the
module holds nothing. Opening with 1001 wei instead gives the attacker 1 of 1001 pTokens: a 1e18
deposit at the inflated rate now reverts with `zero pTokens`, a 5,000 deposit mints 1000 pTokens,
and the attacker's 1 pToken redeems about 4.9975 of the 5,000 plus 1001 wei it put in.

**Provenance.** MixBytes recommended about 1000 dead shares on the initial mint plus a check
that the minted amount is greater than 0; the report marks the finding fixed in
pike-local-markets 8eec330, where `PTokenModule.mintFresh` sets `totalSupply` to the full first
mint, credits `mintTokens - MINIMUM_DEAD_SHARES` (1000, in `PTokenStorage`) and adds
`require(mintTokens != 0, ZeroTokensMinted())`. The patch applies those two changes to this
PoC's simplified `deposit`; the error string is the one the PoC's fixed control already uses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep.sol](patch/src/test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep.sol);
[test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep_patch.sol](test/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deposit_mints_zero_ptokens` (control, original code) | PASS: victim mints 0 pTokens, attacker ends with 10,000 + 1 wei, profit 5,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Panic(0x11)`; victim keeps 5,000, no pTokens minted, module cash 0 |
| `test_patched_adaptedAttackLosesDonation` (1001 wei opening) | PASS: a 1e18 deposit reverts with `zero pTokens`; a 5,000 deposit mints 1000 pTokens; the attacker's 1 pToken redeems 4.9975 |
| `test_patched_depositAndRedeemStillWork` (functionality) | PASS: first deposit of 1e18 mints 1e18 - 1000, a second deposit mints 1:1, both redeem in full; 1000 wei stay behind the dead shares |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed module. "Go to the fix" stops on the `MINIMUM_DEAD_SHARES`
constant: the compiler attributes the checked `amount - MINIMUM_DEAD_SHARES` subtraction to it,
and that is where the 1 wei opening deposit underflows.

## How to reproduce

```bash
cd 62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep_exp
forge test -vv
```

test_exploit_deposit_mints_zero_ptokens asserts profit of 5,000 and a victim pToken balance of 0. test_control_requires_positive_ptokens asserts the victim keeps 5,000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62693-inflation-attack-in-ptokenmoduledeposit-draining-initial-dep.md
- MixBytes Pike report: https://github.com/mixbytes/audits_public/blob/master/NUTS%20Finance/Pike/README.md#1-inflation-attack-in-ptokenmoduledeposit-draining-initial-deposits
