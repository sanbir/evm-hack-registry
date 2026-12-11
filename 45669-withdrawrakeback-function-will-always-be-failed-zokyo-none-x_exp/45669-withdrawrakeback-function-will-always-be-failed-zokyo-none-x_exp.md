# Xyro: withdrawRakeback always reverts and earned XYRO stays in the treasury

> **Vulnerability classes:** `vuln/dependency/unsafe-external-call` · `vuln/dos/frozen-funds`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 XYRO of earned rakeback cannot be withdrawn |
| **Vulnerable contract** | `Treasury.withdrawRakeback` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Mint is called through an interface that expects a bool |

## TL;DR

`withdrawRakeback` debits `earnedRakeback` and calls `IERC20Mint.mint`, which is declared `returns (bool)`. `XyroToken.mint` writes the balance and returns no data. The ABI decode reverts, the debit rolls back, and the 1000 XYRO claim stays stuck. A mint that returns `true` pays the same claim.

## The vulnerable code

```solidity
function withdrawRakeback(uint256 amount) public {
    require(earnedRakeback[msg.sender] >= amount, "Amount is greated than earned rakeback");
    earnedRakeback[msg.sender] -= amount;
    IERC20Mint(address(token)).mint(msg.sender, amount);
}
```

Drop `returns (bool)` from the interface so it matches `XyroToken.mint`.

## Root cause

The treasury and the token disagree on the mint return type. The high-level call requires 32 bytes of returndata that the token never writes.

## Preconditions

- The caller has `earnedRakeback` of 1000 XYRO.
- The treasury's token is the Xyro token whose mint returns nothing.

## Attack walkthrough

1. Credit 1000 XYRO of earned rakeback. The credit event logs that stored balance.
2. `withdrawRakeback(1000)` debits the mapping and calls mint.
3. The call reverts because the returndata is empty.
4. The caller still holds 0 XYRO and `earnedRakeback` is still 1000.

## Diagrams

```mermaid
flowchart TD
    A["earnedRakeback is 1000 XYRO"] --> B["withdrawRakeback calls mint"]
    B --> C["Interface expects a bool"]
    C --> D["XyroToken.mint returns no data"]
    D --> E["Call reverts and the 1000 XYRO stays unclaimed"]
```

## Impact

Every rakeback claim reverts. The 1000 XYRO credited in this run cannot be withdrawn until the interface matches the token.

## Fix

**Declare IERC20Mint.mint without a bool return, matching the Xyro token.** The interface's
`mint` loses `returns (bool)`, so the treasury's call expects no returndata, which is exactly what
`XyroToken.mint` returns. `withdrawRakeback`'s code is unchanged (only its comment changes); the
storage layout and the external interfaces of `Treasury` and `XyroToken` are as before. This is
the fix Xyro shipped ([xyro-io/smart-contracts PR #26](https://github.com/xyro-io/smart-contracts/pull/26/commits/10ef6ea16b1ef1c182462e11bcdc0eae27c3bec1)).

```diff
 interface IERC20Mint {
-    function mint(address to, uint256 value) external returns (bool);
+    function mint(address to, uint256 value) external; // FIX: no bool, matching XyroToken.mint
 }
 
 contract Treasury {
     ...
     function withdrawRakeback(uint256 amount) public {
         require(earnedRakeback[msg.sender] >= amount, "Amount is greated than earned rakeback");
         earnedRakeback[msg.sender] -= amount;
-        IERC20Mint(address(token)).mint(msg.sender, amount); // @> VULN: mint is declared to return bool, XyroToken.mint returns nothing
-        // FIX: drop `returns (bool)` from IERC20Mint.mint so it matches XyroToken
+        IERC20Mint(address(token)).mint(msg.sender, amount); // FIX: the interface expects no return data, as XyroToken.mint returns none
+        // IERC20Mint.mint no longer declares `returns (bool)`, so no bool is decoded here
     }
```

**Why it stops the exploit.** The harm is the claim that cannot be paid: `withdrawRakeback(1000 XYRO)`
reverted on decoding a bool from the token's empty returndata, so the earner kept 0 XYRO and
1000 XYRO of `earnedRakeback` stayed stuck. With the fix the call no longer decodes a return value,
the token mints 1000 XYRO to the earner and the debit stays. The PoC's `run()` requires the claim to
have reverted, so on the patched code it reverts with `withdraw did not revert` and is rolled back.
Making the same claim directly (credit 1000 XYRO, then `withdrawRakeback(1000 XYRO)` from the same
address) leaves the earner with 1000 XYRO and `earnedRakeback` at 0.

**Provenance.** Zokyo recommended either matching the interface to the token or making the token's
`mint` return a value. Xyro took the first option: commit `10ef6ea` ("Treasury: IERC20Mint interface
mint() fix", merged in PR #26) removes `returns (bool)` from `IERC20Mint.mint` in `Treasury.sol`.
The patch applies that one-line change verbatim to the PoC's interface.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x.sol](patch/src/test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x.sol);
[test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x_patch.sol](test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x_patch.sol)
runs the same `Exploit` against it.

```bash
cd 45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_reverts_and_rakeback_stays` (control, original code) | PASS: the claim reverts, the earner holds 0 XYRO, `earnedRakeback` stays 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw did not revert`; the same 1000 XYRO claim then mints 1000e18 XYRO and leaves `earnedRakeback` at 0 |
| `test_patched_partialClaimsAndLimitStillWork` (functionality) | PASS: claims of 400 and 600 mint exactly what is debited, a claim of 601 against 600 remaining and a claim with no earned balance revert with `Amount is greated than earned rakeback` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed treasury. "Go to the fix" stops on the mint call, which no longer expects a bool.

## How to reproduce

```bash
cd 45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x.md
- Zokyo review: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-08-29-Xyro.md
