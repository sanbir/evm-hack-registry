# Pepper — minting limit uses `totalSupply`, blocking legitimate minter airdrops

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/mint/shared-cap · genome: wrong-condition · permanent · reward-accounting

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt). PoC:
> [test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb_exp.sol](test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.md -->
<!-- date: 2024-08 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/halborn` · `has/poc` · `severity/high` · `sector/staking` · `sector/token` · genome: `wrong-condition` · `permanent` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — once claims (or any non-minter mint path) push `totalSupply` to 40% of max, `MINTER_ROLE` airdrops permanently revert |
| **Protocol** | [Pepper](https://www.halborn.com/audits/pepper/pepper) |
| **Vulnerable code** | `mint` — `require(totalSupply() + amount <= MINT_LIMIT)` |
| **Bug class** | Shared cap across independent mint paths |
| **Finding** | Halborn — Pepper · #52222 |
| **Report** | [halborn.com/audits/pepper/pepper](https://www.halborn.com/audits/pepper/pepper) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.md) |
| **Status** | Audit finding — fixed with separate `minterRoleMintedAmount` tracker. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `mint` (MINTER_ROLE) caps against **global** `totalSupply`, intended as a 40% airdrop budget.
2. `claim` also increases `totalSupply` outside that role.
3. After claims alone hit `MINT_LIMIT`, minter airdrops revert even if minters minted 0.
4. HARM: planned airdrop of 500 tokens is blocked forever (liveness/availability).

---

## The vulnerable code

```solidity
function mint(address to, uint256 amount) public {
    require(hasRole(MINTER_ROLE, msg.sender), "Must have minter role to mint");
    uint256 _amount = totalSupply() + amount;
    require(_amount <= MINT_LIMIT, "Minting exceeds 40% of total supply"); // @> VULN
    ...
}
```

## Root cause

The 40% budget was meant for controlled minter mints but is enforced on the sum of **all** supply sources.

## Preconditions

- Claim (or other non-minter) mint path can grow supply toward `MINT_LIMIT`.
- Airdrop still needs to call `mint` afterward.

## Attack walkthrough

1. User claims `CLAIM_AMOUNT == MINT_LIMIT` (40% of max).
2. Minter calls `mint(recipient, 500 ether)` → reverts.
3. **HARM:** legitimate airdrop permanently blocked.

## Diagrams

```mermaid
flowchart LR
    Claim["claim path grows totalSupply"] --> Cap["totalSupply == MINT_LIMIT"]
    Cap --> Block["mint by MINTER_ROLE reverts"]
    Block --> Harm["airdrop recipients unpaid"]
```

## Impact

Disrupted token distribution / airdrops; entitled users never receive minter-path tokens.

## Sources

- [AuditVault finding #52222](https://github.com/Auditware/AuditVault/blob/main/findings/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.md)
- [Halborn report — Pepper](https://www.halborn.com/audits/pepper/pepper)
- Remediation hash: `bccbd7a5747d4ef6586581ec93ac77e0d8a4de45`

## Fix

**Cap minter-role mints with a separate `minterRoleMintedAmount` tracker.** `mint` now adds `amount` to `minterRoleMintedAmount` and requires that total to stay within `MINT_LIMIT`. Claims still grow `totalSupply` and are still checked against `MAX_SUPPLY`; they no longer consume the minter budget. Existing storage fields stay in place; the tracker is appended after `admin`. This is the fix Pepper shipped on the live token ([verified Pepper.sol](https://chiliscan.com/address/0x60F397acBCfB8f4e3234C659A3E10867e6fA6b67/contract/88888/code)).

```diff
     mapping(address => bool) public hasClaimed;
     address public admin;
+    uint256 public minterRoleMintedAmount;
 
     constructor() {
         admin = msg.sender;
@@
     function mint(address to, uint256 amount) public {
         require(isMinter[msg.sender], "Must have minter role to mint");
-        uint256 _amount = totalSupply + amount;
-        require(_amount <= MINT_LIMIT, "Minting exceeds 40% of total supply"); // @> VULN: limit keyed off totalSupply, so claims consume the minter budget
-        // FIX: track minterRoleMintedAmount separately; require(minterRoleMintedAmount + amount <= MINT_LIMIT)
-        require(_amount <= MAX_SUPPLY, "Max supply reached");
+        uint256 newMinterRoleMintedAmount = minterRoleMintedAmount + amount;
+        require(newMinterRoleMintedAmount <= MINT_LIMIT, "Minting exceeds 40% of total supply for the minter role");
+        uint256 newTotalSupply = totalSupply + amount;
+        require(newTotalSupply <= MAX_SUPPLY, "Max supply reached");
+        minterRoleMintedAmount = newMinterRoleMintedAmount;
 
         _mint(to, amount);
     }
```

**Why it stops the exploit.** The run still has the claimant mint `CLAIM_AMOUNT == MINT_LIMIT` (400_000 ether). The minter then calls `mint(recipient, 500 ether)`. On the original code that call reverted because `totalSupply + 500 ether > MINT_LIMIT`. With the tracker still at 0, `500 ether <= MINT_LIMIT` holds, the airdrop lands, and the exploit's `require(!ok, "mint should have reverted")` fails, rolling the run back. The same claim-then-mint sequence without that assertion leaves the recipient with 500 ether and `totalSupply` at 400_500 ether.

**Provenance.** Halborn HAL-01 recommended a separate `minterRoleMintedAmount` tracker. Pepper implemented it: the live Pepper token on Chiliz (`0x60F397acBCfB8f4e3234C659A3E10867e6fA6b67`) exposes `minterRoleMintedAmount` and `mint` uses the shipped revert string `"Minting exceeds 40% of total supply for the minter role"`. Halborn's sample used the shorter `"... for minter role"`; the patch follows the deployed contract. The PoC keeps its `isMinter` check and claim path.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.sol](patch/src/test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb.sol); [test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb_patch.sol](test/52222-minting-limit-calculation-may-prevent-legitimate-claims-halb_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: claims fill `MINT_LIMIT` (400_000 ether); minter balance stays 0 |
| `test_mintRevertsAfterClaimFillsLimit` (control, original code) | PASS: `mint` reverts with `Minting exceeds 40% of total supply` after a claim fills the cap |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `mint should have reverted`; the same claim-then-mint sequence then credits 500 ether to the minter |
| `test_patched_claimAndMinterMintStayIndependent` (Pepper still works) | PASS: minter mint and claim both succeed; a further 500 ether airdrop lands after claims filled `MINT_LIMIT`; mint still reverts once the minter budget is exhausted |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed Pepper. "Go to the fix" stops on the `minterRoleMintedAmount` check that now lets the airdrop through.
