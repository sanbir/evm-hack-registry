# USSD mintRebalancer — anyone can mint unbacked supply

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/state-update · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala.md -->
<!-- date: 2023-05 -->

## Key info

| | |
|---|---|
| **Protocol** | USSD (Autonomous Secure Dollar) |
| **Finding** | Sherlock 2023-05 H-8, AuditVault 19137 |
| **Vulnerable code** | `USSD.mintRebalancer` / `USSD.burnRebalancer` |
| **Harm** | 9,000 unbacked USSD minted; collateral factor falls from 1.0 to 0.1 |
| **Chain** | local synthetic |

## TL;DR

`mintRebalancer` and `burnRebalancer` are public. They were supposed to be `onlyBalancer`. An unprivileged caller mints 9,000 USSD onto the token contract against 1,000 of existing collateral. `collateralFactor()` is `assets * 1e6 / totalSupply`, so the peg reading falls from `1e6` to `1e5`. The same missing check lets anyone burn the contract's USSD inventory.

## The vulnerable code

```solidity
function mintRebalancer(uint256 amount) public {
    // @> VULN: no onlyBalancer — any caller mints unbacked USSD onto this contract.
    token.mint(address(this), amount);
}

function burnRebalancer(uint256 amount) public {
    // @> VULN: no onlyBalancer — any caller burns the protocol's USSD inventory.
    token.burn(address(this), amount);
}
```

The audited functions are `_mint(address(this), amount)` and `_burn(address(this), amount)` with no modifier. This reduction keeps that effect on a minimal ERC-20.

## Root cause

The rebalancer is the only component that should change USSD supply when it defends the peg. Without `onlyBalancer`, supply is a public input. `collateralFactor` divides by `totalSupply`, so every extra token makes the protocol look less collateralized and makes the rebalancer's next trade the wrong size. Minting `type(uint256).max - totalSupply()` also bricks every later mint; this PoC uses a 9x inflation so the factor change is exact.

## Preconditions

USSD has a non-zero supply and a recorded collateral balance. No role, signature, or token approval is required.

## Attack walkthrough

1. Supply is 1,000 and collateral is 1,000, so `collateralFactor` is `1e6`.
2. The attacker calls `mintRebalancer(9000e18)`.
3. The token contract's USSD balance rises by 9,000 and total supply becomes 10,000.
4. `collateralFactor` is now `1e5`.

The control adds `onlyBalancer`. The same call from a non-balancer reverts and the factor stays `1e6`.

## Diagrams

```mermaid
flowchart TD
    A["Supply 1000, collateral 1000, factor 1e6"] --> B["Attacker calls mintRebalancer of 9000"]
    B --> C["VULN: no onlyBalancer"]
    C --> D["9000 unbacked USSD minted to the contract"]
    D --> E["collateralFactor falls to 1e5"]
```

## Impact

Unbacked supply is created by anyone. The collateral factor the rebalancer uses to decide how much USSD to mint or burn is wrong by 10x in this case, and the same entry point can burn the protocol's own USSD inventory.

## Remediation

Restrict both functions with `onlyBalancer`.

## Fix

**Restrict mintRebalancer and burnRebalancer to the rebalancer.** Both supply hooks get `onlyBalancer`, which requires `msg.sender == rebalancer`. The controller is the literal `address(0xC071201)`, and it sets the rebalancer with `setRebalancer`. The new variables come after `collateral`, so the storage order is unchanged, and the constructor, `collateralFactor` and every other contract, the exploit included, stay as they were. This is the fix USSD shipped ([ussd-contracts commit 58d1fe0](https://github.com/USSDofficial/ussd-contracts/commit/58d1fe09d64dffa301fe1359f9d1ea2be58dad20)).

```diff
-    function mintRebalancer(uint256 amount) public {
-        // @> VULN: no onlyBalancer — any caller mints unbacked USSD onto this contract.
+    function mintRebalancer(uint256 amount) public onlyBalancer {
+        // FIX: onlyBalancer — only the configured rebalancer can mint USSD onto this contract.
         token.mint(address(this), amount);
     }
 
-    function burnRebalancer(uint256 amount) public {
-        // @> VULN: no onlyBalancer — any caller burns the protocol's USSD inventory.
+    function burnRebalancer(uint256 amount) public onlyBalancer {
+        // FIX: onlyBalancer — only the configured rebalancer can burn the protocol's USSD inventory.
         token.burn(address(this), amount);
     }
 
     function collateralFactor() public view returns (uint256) {
         return (collateral * 1e6) / token.totalSupply();
     }
+
+    // FIX: the rebalancer role, as in USSD: set by the controller, checked by onlyBalancer.
+    address public rebalancer;
+    address public control = address(0xC071201);
+
+    modifier onlyControl() {
+        require(msg.sender == control, "ctrl");
+        _;
+    }
+
+    modifier onlyBalancer() {
+        require(msg.sender == rebalancer, "bal");
+        _;
+    }
+
+    function setRebalancer(address _rebalancer) public onlyControl {
+        rebalancer = _rebalancer;
+    }
 }
```

**Why it stops the exploit.** The attack is one unprivileged call: `mintRebalancer(9000e18)`. `onlyBalancer` requires the caller to be the rebalancer, and none has been appointed, so the call reverts with `bal` before `token.mint` runs. `control` is the literal `address(0xC071201)`, so `setRebalancer` from the exploit reverts `ctrl` and the rebalancer stays unset. The revert unwinds `run()`. Supply stays at 1,000 USSD, the USSD contract holds no unbacked inventory, and `collateralFactor` stays `1e6`, compared with `1e5` on the original code.

**Provenance.** The Sherlock finding recommends making `mintRebalancer` `onlyBalancer`, and the issue links no fix PR. USSD's commit 58d1fe0 (2023-06-12) added `onlyBalancer` to both `mintRebalancer` and `burnRebalancer`. It reused the contract's existing `require(msg.sender == address(rebalancer), "bal")` modifier and the `onlyControl` `setRebalancer`, whose check is `hasRole(STABLE_CONTROL_ROLE, msg.sender)` and reverts `ctrl`. The attacker does not hold that role. This reduced contract had neither modifier, so the patch appends them after `collateralFactor()`. The reduction has no AccessControl. The exploit's constructor is the call that runs `new USSD(token, START_SUPPLY)`, so a `msg.sender` initializer would store the exploit and let it appoint the rebalancer. `control` is the literal `address(0xC071201)`, a fixed protocol address. The playground attacker `0x1111111111111111111111111111111111111111` is a different account, and the exploit is a different contract. No constructor argument is added, and the exploit still calls `new USSD(token, START_SUPPLY)`. `setRebalancer` from the exploit reverts `ctrl`, the rebalancer stays unset, and `run()` still reverts `bal`.

**Verified with Foundry.** Patched source: [patch/src/test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala.sol](patch/src/test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala.sol). Test: [test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala_patch.sol](test/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala_patch.sol).

```bash
cd 19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflates_supply_and_collapses_collateral_factor` (control, original code) | PASS: 9,000 USSD minted onto the USSD contract, supply 1,000 → 10,000, factor `1e6` → `1e5` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts `bal`; supply stays 1,000, USSD's balance 0, factor `1e6` |
| `test_patched_rebalancerCanMintAndBurn` (functionality) | PASS: `setRebalancer` from the exploit reverts `ctrl` and the rebalancer stays unset. The controller `address(0xC071201)` appoints the rebalancer, which mints 250 (factor `800000`) and burns 100 (supply 1,150). An outsider and the controller both get `bal` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `onlyBalancer` check that rejects the exploit's `mintRebalancer` call.

## How to reproduce

```bash
cd 19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19137-h-8-lack-of-access-control-for-mintrebalancer-and-burnrebala.md
- Sherlock contest: https://github.com/sherlock-audit/2023-05-USSD-judging/issues/777
- Audited functions: https://github.com/sherlock-audit/2023-05-USSD/blob/main/ussd-contracts/contracts/USSD.sol
