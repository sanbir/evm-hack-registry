# OmoVault — a donation inflates topOff and Alice cannot redeem

> **Vulnerability classes:** `vuln/logic/state-update` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | OmoVault |
| **Finding** | Pashov Audit Group C-03, AuditVault 53314 |
| **Vulnerable code** | `OmoVault.topOff` sweeps `agentBalance` |
| **Harm** | Bob is paid 40 and Alice's redeem of 20 reverts. The control pays Alice 20. |
| **Chain** | local synthetic |

## TL;DR

Alice and Bob each have 20 in the vault, so `_totalAssets` is 40. The agent holds the 20 it is supposed to return for Bob's redeem. Bob transfers another 20 to the agent before `topOff`. The function pulls the agent's whole balance, pays Bob 40, and subtracts 40 from `_totalAssets`. Alice's later redeem underflows. A vault that pulls `record.assets` instead still has 20 of accounting left, and Alice is paid 20.

## The vulnerable code

```solidity
uint256 agentBalance = asset.balanceOf(msg.sender);
asset.transferFrom(msg.sender, address(this), agentBalance);
asset.transfer(record.receiver, agentBalance);
totalAssets -= agentBalance;
```

The report's fix pulls and forwards `record.assets`, not the agent's token balance.

## Root cause

`topOff` treats the agent's entire token balance as the amount owed to the redeem receiver. A direct transfer to the agent changes that balance without changing the recorded redeem amount, and the same number is subtracted from `_totalAssets`.

## Preconditions

The caller is `agents(0)`, so the agent check passes. The recorded redeem is 20 to Bob. The agent already holds that 20. Bob donates 20 more. The vault contract still holds Alice's 20. `_totalAssets` starts at 40.

## Attack walkthrough

1. Bob transfers 20 to the agent. The agent balance is 40.
2. The agent calls `topOff`.
3. `transferFrom` pulls 40 and `_totalAssets` becomes 0.
4. Bob's balance goes from 20 to 40. His profit in the attack call is 20.
5. Alice's `redeem(20)` reverts. The vault still holds her 20 tokens.
6. The control agent also holds a 20 donation plus 20 of assets. It pulls only `record.assets`. Alice is then paid 20.

## Diagrams

```mermaid
flowchart TD
    A["Bob donates 20 to the agent"] --> B["Agent balance is 40"]
    B --> C["VULN: topOff sweeps 40"]
    C --> D["totalAssets falls to 0"]
    D --> E["Alice redeem of 20 reverts"]
    E --> F["Control pays Alice 20"]
```

## Impact

Bob receives 40 after donating 20, so he keeps 20 that was not his redeem. `_totalAssets` is 0 while the vault still holds Alice's 20, and her redeem reverts. The control leaves `_totalAssets` at 20 and pays her that 20.

## Remediation

Pull and forward `record.assets`, and subtract that amount from `_totalAssets`, as the report's diff shows.

## Fix

**Pull, pay, and subtract `record.assets` in `topOff`.** The vulnerable branch of `topOff` now uses the recorded redeem amount for the pull, the payout, and the `_totalAssets` subtraction. Storage layout and the external interface are unchanged. The control branch already used `record.assets`.

```diff
         if (!useRecord) {
-            uint256 agentBalance = asset.balanceOf(msg.sender);
-            // @> VULN: the whole agent balance, donation included, is swept and subtracted
-            asset.transferFrom(msg.sender, address(this), agentBalance);
-            asset.transfer(record.receiver, agentBalance);
-            totalAssets -= agentBalance;
+            // FIX: a donation to the agent must not change the amount pulled or subtracted
+            uint256 assets = record.assets;
+            asset.transferFrom(msg.sender, address(this), assets);
+            asset.transfer(record.receiver, assets);
+            totalAssets -= assets;
         } else {
```

**Why it stops the exploit.** Bob donates 20 onto the 20 the agent already holds, so the agent balance is 40. Patched `topOff` still pulls 20, pays Bob 20, and leaves `_totalAssets` at 20. The run then hits `require(bobReceived == 40 ether)` and reverts with `bob was not paid 40`. After the revert the vault still holds Alice's 20 and `_totalAssets` is still 40, so Alice can redeem.

**Provenance.** Pashov C-03 recommends replacing `agentBalance` with `record.assets` on the two transfer lines ([report](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)). The PDF marks C-03 Resolved against fixes commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef`, but the GitHub trees named in the report return 404, so the shipped source cannot be inspected. The sample diff leaves `_totalAssets -= agentBalance` unchanged; taken literally that would still subtract the donated balance. The patch adopts the recommendation's intent and also subtracts `record.assets`. The write-up Remediation says the report's diff already subtracts that amount from `_totalAssets`; the report's C-03 diff does not show that line.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o.sol](patch/src/test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o.sol); [test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o_patch.sol](test/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: Bob paid 40, `_totalAssets` wiped, Alice's redeem reverts, 20 stays in the vault |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob was not paid 40`; vault still holds 20, `_totalAssets` still 40, Alice then redeems 20 |
| `test_patched_topOffPaysRecordAndRedeemStillWorks` (functionality) | PASS: donation stays with the agent, Bob is paid 20, Alice redeems the remaining 20 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed vault. "Go to the fix" stops on the `transferFrom` that now pulls `record.assets`.

## How to reproduce

```bash
cd 53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53314-c-03-users-cant-redeem-funds-due-to-malicious-manipulation-o.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md
- Reviewed tree: https://github.com/omo-protocol/omo-mvp/tree/c52b6d39ec34f640533c4fd30310e1fba31f5f39
