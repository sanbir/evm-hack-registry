# Switchboard — uncapped gas rebate drains the pot

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/arithmetic/precision-loss

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Switchboard |
| **Finding** | OtterSec, AuditVault 47983 |
| **Vulnerable code** | `Aggregator.saveResult` |
| **Harm** | The caller is paid 1 + gasUsed * 100 gwei from the pot. That is 100 times the same gas at 1 gwei. |
| **Chain** | local synthetic |

## TL;DR

`saveResult` pays `reward + (remainingGas - gasleft()) * gasPrice` with no cap on the gas it counts. A block builder sets the gas price and does not pay it. This VM reports `tx.gasprice == 0`, so the formula uses a 100 gwei builder price. The fair cost of that gas is `gasUsed * 1 gwei`. The rebate is the 100 gwei figure plus a 1 wei reward, and it is transferred out of a 1 ether pot. The control counts at most 20000 gas and pays 2000000000000001 wei.

## The vulnerable code

```solidity
uint256 remainingGas = gasleft();
/* computation intensive work */
uint256 fullReward = reward + (remainingGas - gasleft()) * price;
if (balanceLeftForInterval >= fullReward && reward != 0) {
    balanceLeftForInterval -= fullReward;
    payable(msg.sender).transfer(fullReward);
}
```

`price` is `tx.gasprice`, or 100 gwei when `tx.gasprice` is 0. The audited expression is `(remainingGas - gasleft()) * tx.gasprice`. The fix caps the counted gas:

```solidity
uint256 spent = remainingGas - gasleft();
if (spent > MAX_REBATE_GAS) spent = MAX_REBATE_GAS;
uint256 fullReward = reward + spent * price;
```

## Root cause

The rebate trusts the caller's gas price and the amount of gas burned inside the snapshot. A builder can raise the price and burn extra gas in the measured window. Ordinary users pay that gas price themselves, so the rebate only makes them whole. A builder does not pay it, so the same formula is a withdrawal from the pot.

## Preconditions

The aggregator holds 1 ether and `balanceLeftForInterval` is 1 ether. `reward` is 1 wei, so the payment branch is taken. The measured work is 40 storage updates. `MAX_REBATE_GAS` on the control is 20000. No timestamp warp.

## Attack walkthrough

1. The caller deposits 1 ether into the aggregator.
2. `saveResult` snapshots `gasleft`, runs the storage loop, and reads `gasleft` again.
3. `fullReward` becomes `1 + gasUsed * 100 gwei`.
4. The aggregator transfers `fullReward` to the caller and subtracts it from the interval balance.

Forge logs `gasUsed` 36357, `rebateWei` 3635700000000001, and `gasSpentWei` 36357000000000. The playground prices the same loop at 32357 gas, so the caller receives 3235700000000001 wei against a 1 gwei cost of 32357000000000 wei. Both rebates are 100 times the 1 gwei cost and both leave the pot short by that rebate. The control pays 2000000000000001 wei.

## Diagrams

```mermaid
flowchart TD
    A["Pot holds 1 ether"] --> B["saveResult snapshots gasleft around a storage loop"]
    B --> C["VULN: rebate is 1 plus uncapped gas times 100 gwei"]
    C --> D["Caller is paid that rebate from the pot"]
    D --> E["1 gwei cost of the same gas is 100 times smaller"]
    E --> F["Control caps the counted gas at 20000 and pays 2000000000000001 wei"]
```

## Impact

The caller receives more wei than the gas costs at 1 gwei. In the playground that is 3235700000000001 wei received against 32357000000000 wei of gas cost, taken from the pot. The capped path pays 2000000000000001 wei for the same work.

## Remediation

Cap the gas counted in the rebate at a constant, as in the patched `saveResult`. A 20000 gas cap pays `1 + 20000 * 100 gwei` instead of the uncapped product.

## Fix

**Cap the gas a saveResult rebate counts at a constant.** `saveResult` clamps the measured gas
to a new constant `MAX_REBATE_GAS` (20000) before multiplying it by the gas price. The constant
takes no storage slot, so the layout is unchanged; it adds one getter and no existing function
changes its signature. The payment condition and the transfer are untouched.

```diff
     int256 public lastResult;
-
+    uint256 public constant MAX_REBATE_GAS = 20_000; // FIX: constant bound on the gas a rebate counts
     event Rebate(uint256 fullReward, uint256 gasUsed);
 
         uint256 price = _price();
-        // @> VULN: uncapped gas delta times the builder gas price, paid from the pot
-        uint256 fullReward = reward + (remainingGas - gasleft()) * price;
-        // FIX: uint256 spent = remainingGas - gasleft(); if (spent > MAX) spent = MAX; fullReward = reward + spent * price;
+        uint256 spent = remainingGas - gasleft();
+        if (spent > MAX_REBATE_GAS) spent = MAX_REBATE_GAS; // FIX: cap the counted gas
+        uint256 fullReward = reward + spent * price;
         gasUsed = (fullReward - reward) / price;
```

**Why it stops the exploit.** The attack is paid for all 36357 gas its window measures, at the
100 gwei builder price: 3635700000000001 wei. With the cap the same call counts 20000 gas and
pays 2000000000000001 wei, the bound the PoC's own control applies. `run()` then reads
`gasUsed == 20000`, its `require(gasUsed > 20_000, "gas above the cap")` fails, and the revert
unwinds the transfer and the funding: the caller gets nothing and the 1 ether seed comes back.
A call that measures less than 20000 gas is paid exactly as before.

**Provenance.** OtterSec recommended a constant boundary on spent gas, and the report lists the
issue as fixed in Switchboard commits `ee13d95` and `168ec96`. Those commits are not in any
public Switchboard repository, so the shipped code and its cap value could not be checked; the
patch implements the recommendation with the 20000 gas cap of this PoC's control. The cap
bounds the gas units counted, so each rebate is at most `reward + 20000 * gasprice`; it does not
bound the gas price a builder sets.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf.sol](patch/src/test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf.sol);
[test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf_patch.sol](test/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_rebate_exceeds_gas_spent` (control, original code) | PASS: 36357 gas counted, rebate 3635700000000001 wei taken from the pot |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `gas above the cap`; no rebate paid, interval balance 1 ether, seed returned |
| `test_patched_rebateBoundedByConstantGas` (same call on a funded pot) | PASS: 20000 gas counted, rebate 2000000000000001 wei instead of 3635700000000001 |
| `test_patched_honestOracleStillPaid` (functionality, 1 gwei gas price) | PASS: a 15035 gas save is paid 15035000000001 wei, the uncapped formula; result stored |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed aggregator. "Go to the fix" stops on the line that caps the counted
gas at 20000.

## How to reproduce

```bash
cd 47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47983-unbounded-gas-rebate-ottersec-none-switchboard-evm-pdf.md
- OtterSec report: https://switchboard.xyz/ (Switchboard EVM review, June 2023)
- Vulnerable function: `contracts/src/aggregator/Aggregator.sol` `saveResult`, as quoted in the finding. Patched in commits `ee13d95` and `168ec96`.
