# Devve — airdrop withdrawal counts minutes as days

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/arithmetic/precision-loss

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_exp.sol](test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma.md -->
<!-- date: 2024-06 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — two days of vesting pays **2880** tokens instead of **2**. The extra is **2878** |
| **Protocol** | Devve `withdrawAirdropTokens` / `getCurrentAirdropBalance` |
| **Vulnerable code** | `airdropTokensPerDay * (elapsed / 60)` |
| **Bug class** | Minutes used where the formula says days |
| **Finding** | Zokyo — Devve · id 37617 |
| **Report** | [Zokyo Devve, 30 Jun 2024](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-06-30-Devve.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma.md) |
| **Status** | The report says the issue was resolved. Reproduced as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`tokensToWithdraw` is supposed to be `airdropTokensPerDay` times the number of days since the last withdrawal. The code divides the elapsed seconds by **60**. Two days is **172800** seconds, **2880** minutes, and **2** days. The caller receives **2880** tokens. Dividing by one day pays **2** and leaves **2878** in the contract.

`run()` does not warp. The block timestamp is already two days after `lastWithdraw`, which was stored when the contract was constructed. The same clock is used for the preview and the withdrawal.

## The vulnerable code

```solidity
uint256 elapsed = block.timestamp - lastWithdraw[msg.sender];
// @> VULN: tokensToWithdraw multiplies airdropTokensPerDay by minutes, not days
tokensToWithdraw = airdropTokensPerDay * (elapsed / 60);
```

`getCurrentAirdropBalance` uses the same division.

## Root cause

The report says both functions multiply `airdropTokenPerDay` by minutes passed, not by days passed.

## Preconditions

- `airdropTokensPerDay` is **1** token.
- `lastWithdraw` is **172800** seconds before the block timestamp.
- The contract holds at least **2880** tokens.

## Attack walkthrough

1. `getCurrentAirdropBalance` returns **2880** tokens.
2. `withdrawAirdropTokens` computes the same number and transfers it.
3. The contract balance is **0**. The fair amount is **2**.

## Diagrams

```mermaid
flowchart TD
  A["Two days have elapsed"] --> B["elapsed divided by 60 is 2880"]
  B --> C["tokensToWithdraw is 2880"]
  C --> D["2880 tokens transfer to the caller"]
  D --> E["Fair payout of 2 would have left 2878"]
```

## Impact

The caller takes **2878** tokens that the daily rate did not vest. Every other claimant is paid from a balance that is already short.

## Remediation

Divide elapsed time by one day before multiplying by `airdropTokensPerDay`, in both the withdrawal and the view.

## Fix

**Divide the elapsed time by one day, not by 60 seconds.** `withdrawAirdropTokens` and
`getCurrentAirdropBalance` now compute `airdropTokensPerDay * (elapsed / 1 days)`. Nothing else
changes: the storage layout and the interface are as before.

```diff
     function getCurrentAirdropBalance(address user) public view returns (uint256) {
         uint256 elapsed = block.timestamp - lastWithdraw[user];
-        return airdropTokensPerDay * (elapsed / 60);
+        return airdropTokensPerDay * (elapsed / 1 days); // FIX: whole days, not minutes
     }
 
     function withdrawAirdropTokens() external {
         uint256 elapsed = block.timestamp - lastWithdraw[msg.sender];
-        // @> VULN: tokensToWithdraw multiplies airdropTokensPerDay by minutes, not days
-        tokensToWithdraw = airdropTokensPerDay * (elapsed / 60);
+        // FIX: tokensToWithdraw multiplies airdropTokensPerDay by whole days elapsed
+        tokensToWithdraw = airdropTokensPerDay * (elapsed / 1 days);
         lastWithdraw[msg.sender] = block.timestamp;
         token.transfer(msg.sender, tokensToWithdraw);
     }
```

**Why it stops the exploit.** The harm is the divisor: 172800 seconds divided by 60 is 2880, so
two days paid 2880 tokens. Divided by `1 days` it is 2, and the preview and the withdrawal both
come to 2 tokens. The run's check that the preview showed 2880 (`require(preview == PAID)`)
reverts with `preview`, the whole run is rolled back, and the airdrop keeps all 2880 tokens.

**Provenance.** Zokyo's recommendation: calculate the number of elapsed days and multiply it by
`airdropTokensPerDay`. The report marks the finding Resolved but links no fix commit, and Devve's
contracts are not public, so the patch follows the recommendation in both functions the finding
names.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma.sol](patch/src/test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma.sol);
[test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_patch.sol](test/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_pays_minutes_instead_of_days` (control, original code) | PASS: preview and payout 2880 tokens for two days, airdrop emptied |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `preview`; preview is 2 tokens, the airdrop keeps 2880, the exploit holds 0 |
| `test_patched_paysOneTokenPerDay` (functionality) | PASS: 2 tokens for 2 days, 0 after 23 hours, 5 more after 5 days; the view matches each payout |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed airdrop. "Go to the fix" stops on the withdrawal that now pays 2 tokens.

## How to reproduce

```bash
cd evm-hack-registry/37617-calculation-of-tokenstowithdraw-is-wrong-zokyo-none-devve-ma_exp
forge test -vv
```

The test warps once, before either contract is constructed. `run()` itself does not warp.

## Sources

- AuditVault finding 37617
- Zokyo, Devve, 30 June 2024
