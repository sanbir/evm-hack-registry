# StationX: native deposits sit on the DAO and the execution call cannot move them

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 ETH sent to the DAO on a native governance-token purchase. The execution call forwards 0 |
| **Vulnerable contract** | `ERC20DAO.updateProposalAndExecution` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Native custody with no value-bearing execution path |

## TL;DR

`_buyGovernanceTokenERC20DAO` sends `msg.value` to the DAO when `depositTokenAddress` is the native token. `updateProposalAndExecution` is the DAO's call-out, and it uses `_contract.call(_data)` with no value. A 1 ETH deposit stays on the DAO. The target observes `msg.value == 0`.

## The vulnerable code

```solidity
payable(_daoDetails.assetsStoredOnGnosis ? _daoDetails.gnosisAddress : dao).call{value: _totalAmount}("");
(bool success,) = _contract.call(_data); // @> VULN: the call forwards no value, so native deposits on the DAO cannot be moved
```

The review's fix adds a `_value` argument and `call{value: _value}`, and makes the function payable so the DAO can attach value without spending its deposits.

## Root cause

Deposits arrive as ETH. The only outbound call cannot name an amount of ETH. There is no withdraw function either.

## Preconditions

- The DAO's deposit token is the native token address.
- A buyer sends 1 ETH through the factory buy path.
- A later execution targets a payable sink.

## Attack walkthrough

1. The buyer calls the factory with 1 ETH.
2. The native branch forwards that 1 ETH to the DAO.
3. Execution calls the sink with empty value.
4. The sink records 0. The DAO balance is still 1 ETH.

## Diagrams

```mermaid
flowchart TD
    A["Buyer sends 1 ETH to the factory"] --> B["Native branch forwards it to the DAO"]
    B --> C["VULN execution call has no value"]
    C --> D["Sink records msg.value of 0"]
    D --> E["DAO balance remains 1 ETH"]
```

## Impact

Every DAO that takes native deposits accumulates ETH it cannot spend, send, or return. This run leaves 1 ETH on the DAO. The same path applies to every later native purchase.

## Remediation

Pass `_value` into `updateProposalAndExecution` and forward it with `call{value: _value}`, as the Pashov diff specifies. Make the function payable if callers should attach fresh ETH instead of spending deposits.

## Fix

**Forward the named value on a DAO execution call.** `updateProposalAndExecution` takes a `_value` argument, is `payable`, and sends that amount with `call{value: _value}`. Storage layout is unchanged. This is the change StationX shipped on [ERC20DAO](https://basescan.org/address/0xa7f9b3ba235d7f406b0815068cb4ed1342f8cc36#code) (`0xa7f9b3ba235d7f406b0815068cb4ed1342f8cc36` on Base).

```diff
-    function updateProposalAndExecution(address _contract, bytes memory _data) external {
+    function updateProposalAndExecution(address _contract, bytes memory _data, uint256 _value) external payable {
         // onlyGnosis / nonReentrant omitted so this execution path can run.
-        (bool success,) = _contract.call(_data); // @> VULN: the call forwards no value, so native deposits on the DAO cannot be moved
+        (bool success,) = _contract.call{value: _value}(_data); // FIX: forward the named value so a native deposit can leave the DAO
         require(success);
     }
```

The fixed function takes the amount as a third argument, so the patched copy of the PoC's `Exploit` names the 1 ETH deposit on its execution call. Nothing else in the `Exploit` changes:

```diff
-        dao.updateProposalAndExecution(address(sink), data); // STORY: execute
+        dao.updateProposalAndExecution(address(sink), data, 1 ether); // STORY: execute
```

**Why it stops the exploit.** The run buys governance tokens with 1 ETH, which the factory forwards to the DAO, then asks the DAO to call the sink. The patched call sends the named 1 ETH, so the sink records 1 ETH instead of 0 and the DAO balance drops to 0. The PoC's own check `require(forwarded == 0, "value moved")` then reverts, and the whole run rolls back with it. Run outside `run()`, the same two steps leave the sink with 1 ETH and the DAO with 0. A call that attaches 0.5 ETH and names 0.5 ETH forwards the fresh value and leaves the 1 ETH deposit on the DAO.

**Provenance.** Pashov C-02 recommends the `_value` argument, `payable`, and `call{value: _value}`. StationX shipped that on the Base `ERC20DAO` linked above. The same deployment also rejects `address(0)` and the emitter (Pashov M-15). This model has no emitter, so that check is left out. `onlyGnosis` and `nonReentrant` are already on the production function and were omitted in this PoC so the execution path can run. Adding the production `onlyGnosis` here would revert the run outright, because it asks `factoryAddress` for `getDAOdetails` and the model's `factoryAddress` (the Exploit) has no such function. So the modifiers stay left out, as in the original PoC.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group.sol](patch/src/test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group.sol);
[test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group_patch.sol](test/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group_patch.sol)
runs the `Exploit` against it.

```bash
cd 41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_native_deposit_stays_in_dao` (control, original code) | PASS: DAO balance 1 ETH, sink `received` 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `value moved` and rolls back (DAO 0, buyer 1 ETH); the same two steps outside `run()` pay the sink 1 ETH and leave the DAO at 0 |
| `test_patched_namedValueMovesTheDeposit` | PASS: `_value` 0 leaves the 1 ETH deposit; `_value` of 1 ETH + 1 wei reverts and leaves it; `_value` of 1 ETH pays the sink 1 ETH and the DAO balance is 0 |
| `test_patched_attachedValueLeavesTheDeposit` | PASS: attaching 0.5 ETH and naming 0.5 ETH pays the sink 0.5 ETH and leaves the 1 ETH deposit on the DAO |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the run against the fixed DAO. "Go to the fix" stops in `ERC20DAO` on the `call{value: _value}` line, which now sends the 1 ETH deposit to the sink.

## How to reproduce

```bash
cd 41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41383-c-02-native-tokens-in-the-daos-are-stuck-pashov-audit-group.md

- Pashov StationX review: https://github.com/pashov/audits/blob/master/team/md/StationX-security-review.md
- Report published from the June 2024 review. The finding file has no genome frontmatter. Severity in the report is Impact High, Likelihood High.
