# Behodler — Double transfer in ERC677 `transferAndCall`

> **Vulnerability classes:** wrong-condition · direct-drain
>
> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.md -->
<!-- date: 2022-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — callers lose 2× the intended amount on every `transferAndCall` |
| **Protocol** | [Behodler](https://behodler.io/) — Flan / ERC677 |
| **Vulnerable code** | `ERC677.transferAndCall` — dual transfer |
| **Finding** | Code4rena — Behodler, 2022-01 · #42454 · [H-03] |
| **Report** | [code4rena.com/reports/2022-01-behodler](https://code4rena.com/reports/2022-01-behodler) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.md) |
| **Compiler** | `^0.8.24` (PoC) |

## TL;DR

`transferAndCall` calls `super.transfer` and then `_transfer` again for the same `_value`, so the sender is debited twice and the receiver is credited twice.

## The vulnerable code

```solidity
function transferAndCall(address _to, uint256 _value, bytes memory _data) public returns (bool success) {
  super.transfer(_to, _value);
  _transfer(msg.sender, _to, _value); // @> VULN
  if (isContract(_to)) {
      contractFallback(_to, _value, _data);
  }
  return true;
}
```

## Root cause

Redundant transfer after the ERC20 base transfer already moved the tokens. Flan inherits ERC677, so all `transferAndCall` users are affected.

## Diagrams

```mermaid
flowchart LR
    A[Caller balance 1000] --> B["transferAndCall(to, 100)"]
    B --> C[super.transfer: -100]
    C --> D["_transfer again: -100"]
    D --> E[Caller -200 / Receiver +200]
```

## Impact

Direct double debit on every Flan `transferAndCall`.

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.md
- Report: https://code4rena.com/reports/2022-01-behodler
- Repo: code-423n4/2022-01-behodler `contracts/ERC677/ERC677.sol`

Taxonomy: `[[wrong-condition]]` · `[[direct-drain]]` · `severity/high` · `sector/dex`

## Fix

**Transfer `_value` once in `ERC677.transferAndCall`.** `transferAndCall` now moves `_value` with a single `_transfer(msg.sender, _to, _value)` and then runs the ERC677 callback. Storage layout and the external interface are unchanged. This is the fix Behodler shipped ([limbo PR #3](https://github.com/Behodler/limbo/pull/3)).

```diff
     function transferAndCall(address _to, uint256 _value, bytes memory _data) public returns (bool success) {
-        super.transfer(_to, _value);
-        _transfer(msg.sender, _to, _value); // @> VULN: second transfer of the same _value — double debit
-        // FIX: remove the line above; super.transfer already moved the tokens.
+        _transfer(msg.sender, _to, _value); // FIX: transfer _value once (Behodler/limbo#3)
         if (isContract(_to)) {
             contractFallback(_to, _value, _data);
         }
```

**Why it stops the exploit.** The recorded run calls `transferAndCall` for 100 FLN. On the original code that call debits the sender twice, so the Exploit drops from 1000 FLN to 800 and the receiver holds 200. With the fix the same call moves 100 FLN once. The run then hits `require(senderBefore - senderAfter == AMOUNT * 2, "double debit")`, which reverts, so the whole `run()` is rolled back: the Exploit keeps 1000 FLN and the receiver holds 0.

**Provenance.** Code4rena recommended removing the extra `_transfer` and keeping `super.transfer` ([H-03](https://code4rena.com/reports/2022-01-behodler)). Behodler confirmed the issue and shipped [Behodler/limbo#3](https://github.com/Behodler/limbo/pull/3), which replaces both transfer lines with `_transfer(_msgSender(), _to, _value)` and also changes the callback from `msg.sender` to `_msgSender()`. This PoC's reduced `ERC677` has no `Context`/`_msgSender()`, so the patch applies the transfer change as `_transfer(msg.sender, _to, _value)` and leaves `contractFallback` on `msg.sender`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.sol](patch/src/test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6.sol); [test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6_patch.sol](test/42454-h-03-double-transfer-in-the-transferandcall-function-of-erc6_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transferAndCallDebitsTwice` (control, original code) | PASS: sender 1000 → 800 FLN, receiver 200 FLN |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `double debit`; Exploit keeps 1000 FLN, receiver holds 0 |
| `test_patched_transferAndCallMovesOnce` (functionality) | PASS: `transferAndCall` of 100 FLN moves 100 once, callback sees 100, plain `transfer` still moves once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `transferAndCall`. "Go to the fix" stops on the single `_transfer` that now moves `_value` once.
