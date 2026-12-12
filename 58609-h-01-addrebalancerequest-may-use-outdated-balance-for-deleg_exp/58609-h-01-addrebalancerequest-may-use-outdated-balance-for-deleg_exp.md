# Kinetiq: rebalance request uses an outdated validator balance

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md -->

## Root cause

ValidatorManager._addRebalanceRequest persists a fixed withdrawal amount validated against the validator balance at request time; closeRebalanceRequest reuses that stale amount and never re-reads the live balance. Rewards accruing between request and close (100e18 -> 110e18) leave 10e18 permanently stuck: a full-deactivation close retrieves only the stale 100e18. (Symmetric case: a balance decrease makes the undelegation revert and freezes the request.)

```solidity
    function _addRebalanceRequest(address validator, uint256 withdrawalAmount) internal {
        require(!_validatorsWithPendingRebalance.contains(validator), "Validator has pending rebalance");
        require(withdrawalAmount > 0, "Invalid withdrawal amount");

        (bool exists, uint256 index) = _validatorIndexes.tryGet(validator);
        require(exists, "Validator does not exist");
        require(_validators[index].balance >= withdrawalAmount, "Insufficient balance");

        validatorRebalanceRequests[validator] = RebalanceRequest({validator: validator, amount: withdrawalAmount}); // @> VULN: persists a FIXED amount validated against the balance at REQUEST time; closeRebalanceRequest reuses this stale amount and never re-reads the live balance
        _validatorsWithPendingRebalance.add(validator);

        emit RebalanceRequestAdded(validator, withdrawalAmount);
    }
```

## Why it's exploitable here

ValidatorManager._addRebalanceRequest persists a fixed withdrawal amount validated against the validator balance at request time; closeRebalanceRequest reuses that stale amount and never re-reads the live balance. Rewards accruing between request and close (100e18 -> 110e18) leave 10e18 permanently stuck: a full-deactivation close retrieves only the stale 100e18. (Symmetric case: a balance decrease makes the undelegation revert and freezes the request.)

## Attack path

```mermaid
flowchart TD
  S0["Setup: enumerable set backing"]
  S1["Setup: HYPE staking token"]
  S2["Setup: rebalance-request event"]
  S3["Request validated at request time"]
  S4["Fixed amount persisted for later"]
  H["ValidatorManager._addRebalanceRequest persists a fixed withd"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L52** — Setup: enumerable set backing: Setup: minimal EnumerableSet/Map doubles back the validator bookkeeping so the marked line stays byte-identical.
2. **L85** — Setup: HYPE staking token: Setup: the HYPE token and HyperLiquid staking double provide real delegate and undelegate transfers.
3. **L175** — Setup: rebalance-request event: Setup: the manager emits RebalanceRequestAdded when a withdrawal request is recorded.
4. **L196** — Request validated at request time: addRebalanceRequest validates withdrawalAmount against the validator's balance as it stands at request time.
5. **L209** — Fixed amount persisted for later: Root cause: the request stores a fixed amount; closeRebalanceRequest reuses it and never re-reads the live balance, so rewards accrued in between are left behind.
6. **L222** — Close reuses the stale amount: On close the validator is looked up and the stale stored amount is undelegated — 10e18 of accrued rewards stay permanently stuck.

## Fix

**Size the rebalance withdrawal from the validator's latest balance at close.** `_addRebalanceRequest`
now also records whether the request covers the validator's whole balance (one `bool` mapping,
appended after the last state variable), and `closeRebalanceRequest` re-reads the validator's
latest reported balance: a full-balance request withdraws all of it, rewards included, and no
request withdraws more than the validator holds. The stored request, the storage layout before the
new mapping and the external interface are unchanged.

```diff
     StakingL1 internal L1;
-
+    mapping(address => bool) private _fullWithdrawal; // FIX: request covers the whole balance -> close withdraws the latest balance
     event RebalanceRequestAdded(address validator, uint256 amount);
```

```diff
         validatorRebalanceRequests[validator] = RebalanceRequest({validator: validator, amount: withdrawalAmount}); // @> VULN: persists a FIXED amount validated against the balance at REQUEST time; closeRebalanceRequest reuses this stale amount and never re-reads the live balance
         _validatorsWithPendingRebalance.add(validator);
-
+        _fullWithdrawal[validator] = withdrawalAmount == _validators[index].balance; // FIX: remember a full-balance request
         emit RebalanceRequestAdded(validator, withdrawalAmount);
     }
```

```diff
         RebalanceRequest memory request = validatorRebalanceRequests[validator];
-
-        // undelegate exactly the stale stored amount (NOT the live balance)
-        L1.undelegate(validator, to, request.amount);
-        _validators[index].balance -= request.amount;
-
+        uint256 live = _validators[index].balance; // FIX: the latest reported balance, not the one at request time
+        uint256 amount = (_fullWithdrawal[validator] || request.amount > live) ? live : request.amount; // FIX: full request -> all of it; never more than there is
+        L1.undelegate(validator, to, amount);
+        _validators[index].balance -= amount;
+        delete _fullWithdrawal[validator];
         _validatorsWithPendingRebalance.remove(validator);
         delete validatorRebalanceRequests[validator];
```

**Why it stops the exploit.** The manager deactivates the validator by requesting its whole
100e18 balance; 10e18 of rewards then arrive and the oracle reports 110e18. The original close
undelegated the stored 100e18 and left 10e18 stranded on L1. The patched close sees a full-balance
request and undelegates the latest balance, 110e18, so the validator's stake drops to 0. The PoC's
own check that the close retrieved only the stale 100e18 then fails: `run()` reverts with
`close did not use the stale stored amount` and 0 STUCK is recorded. The symmetric case from the
finding is handled too: if slashing drops the balance below the stored amount, the close
withdraws what is left instead of reverting and freezing the request. A partial request still
withdraws exactly the amount requested.

**Provenance.** Pashov Audit Group's H-01 recommends that `closeRebalanceRequest()` check the
validator's up-to-date balance, and that the manager get a way to withdraw everything the
validator holds at that moment
([report](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)).
The report's fixes-review commit is in Kinetiq's private repository, so the shipped change could
not be checked. Kinetiq's later public code ([`src/ValidatorManager.sol` in the Code4rena 2025-04 Kinetiq
contest repository](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/ValidatorManager.sol)) redesigned the flow instead: withdrawals are issued at request time and the
close only redelegates, which this single-contract reproduction cannot express. The patch
implements both recommendations inside the existing functions without changing the interface;
treating a request equal to the whole balance as "withdraw everything" is our choice.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg.sol](patch/src/test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg.sol);
[test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg_patch.sol](test/58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_staleRebalanceAmount_leavesFundsStuck` (control, original code) | PASS: close retrieves 100e18, 10e18 stuck in the validator |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `close did not use the stale stored amount`; 0 STUCK recorded |
| `test_patched_fullCloseRetrievesAccruedRewards` (functionality) | PASS: full request of 100e18, balance grows to 110e18, close retrieves 110e18, stake 0; a new request afterwards works |
| `test_patched_partialRequestWithdrawsRequestedAmount` (functionality) | PASS: 40e18 request retrieves exactly 40e18, 70e18 stays delegated |
| `test_patched_slashedBalanceDoesNotFreezeRequest` (symmetric case) | PASS: 80e18 request, stake slashed to 70e18, close withdraws the 70e18 instead of reverting |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the line in `closeRebalanceRequest`
that sizes the withdrawal from the latest 110e18 balance.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58609-h-01-addrebalancerequest-may-use-outdated-balance-for-deleg_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
