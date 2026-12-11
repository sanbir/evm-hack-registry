# Autonomint — `ABONDToken::transferFrom` corrupts `userStates` and enables Treasury ETH theft

> **Vulnerability classes:** vuln/accounting/state-key · vuln/token/erc20-inconsistency · vuln/logic/direct-drain

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all_exp.sol](test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.md -->
<!-- date: 2024-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/lending` · `sector/stable` · `sector/token` · `platform/sherlock` · `has/github` · `has/poc` · `severity/high` · `impact/loss-of-funds/direct-drain` · genome: `missing-modifier` · `direct-drain` · `liquidation-underwater` · `reentrancy-guard` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — duplicated high-`ethBacked` State on the spender lets them redeem inflated ETH from Treasury |
| **Protocol** | [Autonomint Colored Dollar V1](https://github.com/sherlock-audit/2024-11-autonomint) — `ABONDToken.transferFrom` |
| **Vulnerable code** | `userStates[msg.sender] = fromState` after `_debit` (should be `userStates[from]`) |
| **Bug class** | Wrong mapping key / dual-ledger ERC20 |
| **Finding** | Sherlock — 2024-11-autonomint · #45462 (H-9) · reporter **tjonair** |
| **Report** | [2024-11-autonomint-judging](https://github.com/sherlock-audit/2024-11-autonomint-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.md) |
| **Status** | Audit finding. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `transferFrom` debits the `from` State, then writes it to **`msg.sender`**.
2. The true `from` keeps their full `ethBacked` State; the spender inherits a
   quasi-copy of the rich State.
3. `redeemYields` pays `aBondAmount * ethBacked / PRECISION` using the
   duplicated State against the spender's ERC20 balance.
4. A poor account can redeem ~2× ETH after transferFrom-ing 1 wei from a rich account.

---

## The vulnerable code

```solidity
fromState = Colors._debit(fromState, uint128(value));
userStates[msg.sender] = fromState; // @> VULN: should be userStates[from]
super.transferFrom(from, to, value);
```

**Fix:**

```diff
-       userStates[msg.sender] = fromState;
+       userStates[from] = fromState;
```

---

## Root cause

Dual accounting (ERC20 balances + colored `userStates`) updates the wrong
address key after debit, breaking EIP-20 semantics and yield redemption.

## Preconditions

- Account with high `ethBacked` approves the attacker.
- Attacker holds some ABOND with lower `ethBacked`.
- Treasury has ETH to pay redemptions.

## Attack walkthrough

1. account1: 100 ABOND, ethBacked=2e18. account2: 10 ABOND, ethBacked=1e18.
2. account1 approves account2 for 1 wei; account2 `transferFrom` → account3.
3. account2's `userStates` now carries ethBacked=2e18.
4. account2 redeems 10 ABOND → ~20 ETH instead of ~10 ETH.

## Diagrams

```mermaid
sequenceDiagram
  participant A1 as account1 rich
  participant A2 as account2 attacker
  participant T as ABONDToken
  participant Tr as Treasury

  A1->>T: approve A2 for 1
  A2->>T: transferFrom A1 to A3 amount 1
  Note over T: userStates[A2] = debited rich State
  A2->>Tr: redeemYields A2 bal
  Tr-->>A2: ETH at inflated ethBacked
```

## Impact

Treasury ETH theft; broken ABOND accounting; EIP-20 non-compliance for colored state.

## Fix

**Write the debited State back to the owner, not the spender.** In `ABONDToken.transferFrom`
the debited `fromState` is stored in `userStates[from]` instead of `userStates[msg.sender]`.
That one line is the only change: the storage layout, the interface, `Colors._credit` /
`Colors._debit` and the ERC20 bookkeeping are as before.

```diff
         // update sender state
         fromState = Colors._debit(fromState, uint128(value));
-        userStates[msg.sender] = fromState; // @> VULN: writes debited State to msg.sender, NOT to `from`
+        userStates[from] = fromState; // FIX: the debited State goes back to the owner `from`, not to the spender
         // FIX: userStates[from] = fromState;
```

**Why it stops the exploit.** The attack needs `transferFrom` to copy account1's State
(`ethBacked` = 2e18) onto account2, the spender. With the fix the debit lands on account1 and
account2's State is never written, so it keeps its own 10e18 ABOND at 1e18 `ethBacked`. The run's
check that the State was duplicated (`require(ethBacked2After == RICH_ETH_BACKED)`) reverts with
`state not duplicated onto attacker` and the whole run is rolled back: account2 receives 0 ETH
instead of the 20 ETH of the vulnerable run. Driving the same steps by hand without that check,
account2 redeems its full balance for exactly the honest 10 ETH and the Treasury keeps the rest.

**Provenance.** The Sherlock report's Mitigation
([2024-11-autonomint-judging #636](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/636)):
update the State of `from`, not of `msg.sender`. Sherlock's bot recorded on the issue that the
protocol team fixed it in Autonomint/Blockchain PR #15; that repository is private, so the shipped
diff could not be checked, and the patch applies the report's one-line change.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.sol](patch/src/test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.sol);
[test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all_patch.sol](test/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: account2 redeems 20 ETH for 10e18 ABOND (honest: 10 ETH) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `state not duplicated onto attacker`; account2 gets 0 ETH, the Treasury is never drained |
| `test_patched_spenderRedeemsOnlyHonestAmount` (same steps by hand) | PASS: after `transferFrom` account2 keeps 1e18 `ethBacked` and redeems exactly 10 ETH; the Treasury keeps 40 of 50 ETH |
| `test_patched_transferFromDebitsOwner` (functionality) | PASS: a 30e18 `transferFrom` leaves the owner at 70e18, credits the receiver 30e18 at the owner's rate, leaves the spender's State untouched and spends the allowance |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the `userStates[from]` write inside
`transferFrom`.

## Sources

- [AuditVault finding #45462](https://github.com/Auditware/AuditVault/blob/main/findings/45462-h-9-abondtokentransferfrom-does-not-work-as-intended-and-all.md)
- [Sherlock 2024-11-autonomint judging #636](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/636)
- Reduced source: [sherlock-audit/2024-11-autonomint@0d324e0](https://github.com/sherlock-audit/2024-11-autonomint/blob/0d324e04d4c0ca306e1ae4d4c65f0cb9d681751b/Blockchain/Blockchian/contracts/Token/Abond_Token.sol#L147-L170)
