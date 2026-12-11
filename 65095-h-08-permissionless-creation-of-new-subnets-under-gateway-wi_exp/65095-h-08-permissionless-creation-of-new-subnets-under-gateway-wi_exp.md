# Recall gateway books supply and collateral against one native payment

> **Vulnerability classes:** vuln/logic/double-lock · vuln/arithmetic/msg-value

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 of circulating supply and 1000 of collateral are booked after a payment of 1000. The shortfall is 1000 |
| **Vulnerable contract** | `Gateway.lock` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` with value 1000 |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Each native lock checks `msg.value >= value` on its own amount |

```mermaid
flowchart TD
    A["register is called with supply 1000 and collateral 1000"] --> B["The call sends 1000"]
    B --> C["VULN each lock sees msg.value of 1000 and passes"]
    C --> D["The gateway books 2000 and holds 1000"]
    B --> E["Control requires msg.value to cover the sum"]
    E --> F["1000 is rejected and 2000 books 2000"]
```

## TL;DR

`register` locks genesis supply and collateral as two calls. The quoted native branch of `lock` does `require(msg.value >= value)`. Both calls see the same `msg.value`. A payment of 1000 covers a 1000 supply lock and a 1000 collateral lock.

The gateway stores `circSupply` 1000 and `stake` 1000, and `received` is 1000. Booked obligations exceed cash by 1000. The control requires `msg.value >= genesisCircSupply + collateral`. A payment of 1000 reverts. A payment of 2000 books 2000 and holds 2000.

## The vulnerable code

```solidity
function lock(uint256 value) public payable returns (uint256) {
    require(msg.value >= value, "Insufficient funds"); // @> VULN: the second lock still sees the first payment
    checks += 1;
    lastLocked = value;
    return value;
}
```

## Impact

One native payment is counted twice. Here the gateway records 2000 of supply plus collateral against 1000 of cash, so the books are short 1000.

## Fix

**Require one native payment to cover both the supply and the collateral lock.** `register()`
now checks `msg.value >= genesisCircSupply + collateral` before either `lock()` runs. `lock()`,
the storage layout and the interface are unchanged; the one added line moves the rest of the
file down by one.

```diff
     function register(uint256 genesisCircSupply, uint256 collateral) external payable {
+        require(msg.value >= genesisCircSupply + collateral, "Insufficient funds"); // FIX: one payment must cover both native locks
         askedSupply = genesisCircSupply;
         askedCollateral = collateral;
         if (genesisCircSupply > 0) {
```

**Why it stops the exploit.** The attack calls `register(1000, 1000)` with 1000 of value and
relies on each `lock()` comparing that same 1000 with its own amount. The new check compares the
payment with the sum, 2000, so the call reverts with `Insufficient funds` before anything is
booked. The revert unwinds the whole run: no supply, no stake, no over-booked marker, and the
1000 goes back to the caller. A subnet that pays 2000 registers as before.

**Provenance.** Derived. The finding recommends restricting who may call `register()`, and IPC
upstream shipped that as an owner-approved subnet allowlist
([consensus-shipyard/ipc PR #1344](https://github.com/consensus-shipyard/ipc/pull/1344)). That
fix limits who can register; it does not remove the double count this PoC models: the native
branch of `lock()` on upstream `main` still checks `msg.value >= value` per asset. It also cannot
hold in this model, where the exploit deploys the gateway and would own any allowlist. The patch
therefore removes the modeled root cause, the same rule as the PoC's `GatewayFixed` control. In
the real facet only the amounts whose asset kind is native would be summed; here both are native.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi.sol](patch/src/test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi.sol);
[test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi_patch.sol](test/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_books_2000_after_paying_1000` (control, original code) | PASS: supply 1000 and stake 1000 booked against 1000 received, shortfall 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Insufficient funds`; no supply or stake booked, gateway holds 0, the 1000 is returned |
| `test_patched_fullPaymentRegisters` (functionality) | PASS: paying 2000 books supply 1000 and stake 1000, both locks run, books equal cash |
| `test_patched_collateralOnlyRegisters` (functionality) | PASS: collateral-only registration with 1000 books stake 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed gateway. "Go to the fix" stops on the new check in `register()`,
which reverts before either lock runs.

## How to reproduce

```bash
cd 65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi_exp
forge test -vv
```

`test_exploit_books_2000_after_paying_1000` asserts supply 1000, stake 1000, and cash 1000. `test_control_requires_the_sum` asserts 1000 reverts and 2000 books the cash.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/65095-h-08-permissionless-creation-of-new-subnets-under-gateway-wi.md
- Code4rena report: 2025-02-recall
