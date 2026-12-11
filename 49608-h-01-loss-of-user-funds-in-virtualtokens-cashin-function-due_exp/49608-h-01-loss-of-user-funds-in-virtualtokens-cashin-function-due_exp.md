# VirtualToken cashIn mints msg.value and locks the ERC20 deposit

> **Vulnerability classes:** vuln/logic/mint-amount · vuln/defi/deposit

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 USDT is pulled into the virtual token and the depositor is minted 0 shares |
| **Vulnerable contract** | `VirtualToken.cashIn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | An ERC20 cash-in mints `msg.value` instead of `amount` |

```mermaid
flowchart TD
    A["The depositor calls cashIn with 100 USDT and no ETH"] --> B["100 USDT is pulled into the virtual token"]
    B --> C["VULN the mint uses msg.value, which is 0"]
    C --> D["The depositor holds 0 shares and the token holds the 100"]
    B --> E["Control mints amount"]
    E --> F["The depositor holds 100 shares against the 100 USDT"]
```

## TL;DR

`cashIn` pulls `amount` of the underlying token, then mints `msg.value`. For an ERC20 that value is 0. A call with 100 USDT and no ETH leaves the virtual token holding 100 and the depositor holding 0 shares.

The fixed `cashIn` mints `amount`. The same 100 USDT deposit credits 100 shares.

## The vulnerable code

```solidity
function cashIn(uint256 amount) external payable {
    asset.transferFrom(msg.sender, address(this), amount);
    lastValue = msg.value;
    _mint(msg.sender, msg.value); // @> VULN: ERC20 cash-in mints msg.value, which is 0
}
```

## Impact

The depositor pays 100 USDT and receives nothing back. The 100 sits in the virtual token.

## Fix

**Mint the deposited amount in cashIn, not msg.value.** The mint call in `cashIn` passes
`amount`, the value `transferFrom` just pulled, instead of `msg.value`. That is the only change:
the storage layout, the interface and the `transferFrom` call are as before.

```diff
         pulled = amount;
         asset.transferFrom(msg.sender, address(this), amount);
         lastValue = msg.value;
-        _mint(msg.sender, msg.value); // @> VULN: ERC20 cash-in mints msg.value, which is 0
+        _mint(msg.sender, amount); // FIX: mint the amount that was pulled, not msg.value
     }
```

**Why it stops the exploit.** The harm is the 0-share mint: 100 USDT is pulled and `msg.value`,
0 for an ERC20 cash-in, is minted. With the fix the same `cashIn(100e18)` with no ETH mints
100e18 shares against the 100 USDT the token holds. The run's check that it was minted 0
(`require(token.balanceOf(address(this)) == 0, "minted 0")`) reverts with `minted 0`, the whole
run is rolled back and no locked deposit is marked.

**Provenance.** The Code4rena recommendation for this finding
([2024-12 Lambo.win, H-01](https://code4rena.com/reports/2024-12-lambowin)): mint `amount`
instead of `msg.value`. The sponsor confirmed it and linked a fix PR
(`Lambo-Win/Lambo-Virtual-Liquidity-Code4rena` PR 1), which is no longer publicly reachable, so
its exact diff could not be checked; the sponsor's comment describes the same change. The
recommendation's sample also drops the `CashIn` event, which this model does not have; the
patch changes the mint argument only.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due.sol](patch/src/test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due.sol);
[test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due_patch.sol](test/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_erc20_mints_zero` (control, original code) | PASS: 0 shares minted, 100 USDT held by the token, 100 LOCKED-ASSET marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `minted 0`, nothing marked; the same deposit made directly mints 100e18 shares against 100 USDT |
| `test_patched_cashInMintsTheDepositedAmount` (functionality) | PASS: deposits of 30 + 40 and 5 mint 70 and 5 shares; shares equal the 75 USDT backing; a deposit without allowance reverts and mints nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed token. "Go to the fix" stops on the inlined mint, which now records 100e18
instead of 0.

## How to reproduce

```bash
cd 49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due_exp
forge test -vv
```

`test_exploit_erc20_mints_zero` asserts 0 shares and 100 USDT inside the token. `test_control_mints_the_amount` asserts 100 shares.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49608-h-01-loss-of-user-funds-in-virtualtokens-cashin-function-due.md
- Code4rena report: 2024-12-lambowin
