# Clave: withdrawing the rest of a profitable position underflows the fee

> **Vulnerability classes:** `vuln/arithmetic/underflow` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The last 10 tokens stay in the adapter. The second withdraw reverts |
| **Vulnerable contract** | `ClaggBaseAdapter.withdraw` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Gain subtracts deposited minus withdrawn after withdrawn has passed deposited |

## TL;DR

`_handleFee` charges a performance fee when `withdrawn + amount > deposited`, and computes the gain as `amount - (deposited - withdrawn)`. After a user deposits 100, earns 20, and withdraws 110, `withdrawn` is 110. The next 10-token withdraw still enters the fee branch and then underflows `100 - 110`. Those 10 tokens cannot be withdrawn.

## The vulnerable code

```solidity
if (fee > 0 && userInfo.withdrawn + amount > userInfo.deposited) {
    uint256 gain = amount - (userInfo.deposited - userInfo.withdrawn); // @> VULN: deposited - withdrawn underflows once withdrawn exceeds deposited, so the rest of the position cannot be withdrawn
    perfFee = (gain * fee) / 10000;
}
```

The fee is 1000 bps. The first withdraw's gain is 10, so the fee is 1 and the user receives 109. The recommended split is: no profit while `withdrawn + amount <= deposited`; the whole amount is profit once `deposited <= withdrawn`; otherwise the profit is `withdrawn + amount - deposited`.

## Preconditions

- Performance fee is 10 percent. The user is treated as a Clave holder, so the extra non-Clave fee is 0.
- The user deposits 100. The adapter later holds 120.
- The user withdraws 110, which books `withdrawn = 110`, then tries to withdraw the remaining 10.

## Attack walkthrough

1. Deposit 100. `deposited` is 100.
2. Yield of 20 is added. The adapter holds 120.
3. Withdraw 110. Gain is 10, fee is 1, the user receives 109, and `withdrawn` becomes 110.
4. Withdraw 10. `withdrawn + amount` is 120, which is still above `deposited`, so the fee branch runs.
5. `deposited - withdrawn` is `100 - 110` and reverts. The adapter still holds 10.
6. The control treats the whole remainder as profit, charges 1, and pays the user 9. The adapter ends empty.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 100 then earn 20"] --> B["Withdraw 110 and store withdrawn as 110"]
    B --> C["User receives 109 and the fee sink receives 1"]
    C --> D["Withdraw the last 10"]
    D --> E["VULN: 100 minus 110 underflows"]
    E --> F["10 tokens stay in the adapter"]
    D --> G["Control treats the whole 10 as profit"]
    G --> H["User receives 9 more and the adapter is empty"]
```

## Impact

The depositor cannot take the last 10 tokens of a position that has already paid a fee on an earlier profitable withdraw. The adapter balance stays 10, the user balance stays 109, and the fee sink has the 1 token from the first withdraw only.

## Fix

**Treat the whole withdrawal as gain once withdrawn has reached deposited.** The gain line no
longer computes `deposited - withdrawn`. When `deposited <= withdrawn` the whole `amount` is gain;
otherwise the gain is `withdrawn + amount - deposited`. That one line is the only change: the fee
condition, the storage layout and the interface are as before.

```diff
         if (fee > 0 && userInfo.withdrawn + amount > userInfo.deposited) {
-            uint256 gain = amount - (userInfo.deposited - userInfo.withdrawn); // @> VULN: deposited - withdrawn underflows once withdrawn exceeds deposited, so the rest of the position cannot be withdrawn
+            uint256 gain = userInfo.deposited <= userInfo.withdrawn ? amount : userInfo.withdrawn + amount - userInfo.deposited; // FIX: once withdrawn reaches deposited the whole amount is gain; no deposited - withdrawn underflow
             perfFee = (gain * fee) / 10000;
         }
```

**Why it stops the exploit.** The harm is the second withdraw: with `deposited = 100` and
`withdrawn = 110`, the old line computed `100 - 110` and reverted, locking the last 10 tokens.
With the fix the first withdraw is unchanged (gain 10, fee 1, the user receives 109), and the
second withdraw takes the `deposited <= withdrawn` branch: gain 10, fee 1, the user receives 9 and
the adapter is empty. The PoC's run requires the second withdraw to revert, so on the patched
adapter it reverts with `second withdraw did not revert` and is rolled back. Replaying the same
calls as the same depositor, the user ends with 118, the fee sink with 2 and the adapter with 0.
The fee on the last 10 is 1, not 2: it is charged on this withdrawal's gain, not on the lifetime
profit of 20 (the finding's second point).

**Provenance.** Clave fixed the finding in commit `46aece01`, which is not in any public getclave
repository. Cantina's fix review in the
[report](https://cdn.cantina.xyz/reports/cantina_clave_december2024.pdf) describes the shipped
calculation: no profit when `withdrawn + amount <= deposited`, the whole amount when
`deposited <= withdrawn`, otherwise `withdrawn + amount - deposited`. The patch implements those
three cases in this model's `withdraw`. The existing fee condition already handles the first case,
so only the gain line changes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s.sol](patch/src/test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s.sol);
[test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s_patch.sol](test/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_withdraw_reverts_and_locks_10` (control, original code) | PASS: second withdraw reverts, 10 stuck in the adapter, user holds 109 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `second withdraw did not revert`; the replayed calls leave the adapter at 0, the user at 118, the fee sink at 2 |
| `test_patched_feeChargedOnlyOnGain` (functionality) | PASS: withdraw 60 pays no fee; after 20 of yield, withdraw 50 pays 1 and withdraw 10 pays 1; user 118, sink 2, adapter 0 |
| `test_patched_noProfitNoFee` (functionality) | PASS: deposit 100, withdraw 100, no fee |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed adapter. "Go to the fix" stops on the gain line during the second
withdraw, where the remaining 10 is now counted as gain instead of underflowing.

## How to reproduce

```bash
cd 46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s_exp
forge test -vv
```

`test_exploit_second_withdraw_reverts_and_locks_10` asserts the revert and the stuck 10. `test_control_entire_remainder_is_profit` asserts the adapter is empty and the user received 118 across both withdraws.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46277-claggbaseadapter-handlefee-incorrectly-calculates-the-user-s.md
- Cantina report: https://cdn.cantina.xyz/reports/cantina_clave_december2024.pdf
- Fix commit noted by Cantina: `46aece01`
