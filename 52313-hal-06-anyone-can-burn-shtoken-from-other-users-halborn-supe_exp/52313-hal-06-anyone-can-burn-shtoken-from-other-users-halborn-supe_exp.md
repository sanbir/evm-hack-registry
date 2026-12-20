# Anyone can burn another account's SHToken

> **Vulnerability classes:** vuln/access-control/public-burn · vuln/defi/token-burn

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice holds 10 SHToken. Another caller burns all 10 |
| **Vulnerable contract** | `SHToken.burn` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `burn(account, amount)` does not check the caller |

```mermaid
flowchart TD
    A["Alice holds 10 SHToken"] --> B["Another caller calls burn with Alice and 10"]
    B --> C["VULN the balance check is the only gate"]
    C --> D["Alice's balance is 0"]
    B --> E["Control requires the token owner"]
    E --> F["The same call reverts and Alice keeps 10"]
```

## TL;DR

`burn` checks that the amount is non-zero and that `account` holds it. It does not check `msg.sender`. Alice is minted 10. The caller burns that 10. Her balance is 0.

The owner-only burn reverts for a third party. Alice still holds 10.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
function burn(address account, uint256 amount) external {
    require(amount > 0, "Amount must be greater than zero");
    require(balanceOf(account) >= amount, "Insufficient balance");
    _balance[account] -= amount;
    burned += amount; // @> VULN: any caller can burn another account's balance
}
```

## Impact

Any account can destroy another holder's tokens. Here that is Alice's entire balance of 10.

## Fix

**Restrict SHToken.burn to the product's BURNER_ROLE.** `burn` now carries
`onlyRole(BURNER_ROLE)`. The constructor grants that role to a named `PRODUCT`
constant, matching SuperHedge's grant to the constructor `product` argument.
Storage of the original fields is unchanged; `_roles` is appended. The external
`burn(address,uint256)` selector is unchanged. This is the fix SuperHedge shipped
([v1-core commit 120bb62](https://github.com/superhedge-finance/v1-core/commit/120bb6214c2bdf89be1a005f7c1de2478fb08643)).

```diff
     address public lastCaller;
+    bytes32 public constant BURNER_ROLE = keccak256("BURNER_ROLE");
+    address public constant PRODUCT = address(0xBEEF); // FIX: product is named, not the deployer (SuperHedge: constructor product)
+    mapping(bytes32 => mapping(address => bool)) internal _roles;
 
     constructor() {
         owner = msg.sender;
+        _roles[BURNER_ROLE][PRODUCT] = true;
     }
 
     function mint(address to, uint256 amount) external {
         _balance[to] += amount;
     }
 
-    function burn(address account, uint256 amount) external {
+    modifier onlyRole(bytes32 role) {
+        require(_roles[role][msg.sender], "missing role");
+        _;
+    }
+
+    function burn(address account, uint256 amount) external onlyRole(BURNER_ROLE) {
         lastCaller = msg.sender;
         require(amount > 0, "Amount must be greater than zero");
         require(balanceOf(account) >= amount, "Insufficient balance");
         _balance[account] -= amount;
         lastFrom = account;
         lastAmount = amount;
-        burned += amount; // @> VULN: any caller can burn another account's balance
+        burned += amount;
     }
```

**Why it stops the exploit.** `Exploit.run()` still mints 10 to Alice and then
calls `burn(Alice, 10)`. The caller is the Exploit contract, which does not hold
`BURNER_ROLE`, so `onlyRole` reverts with `missing role`. `run()` reverts with
it: Alice's 10 is never destroyed and the BURNED marker is never minted
(Playground profit 0). `PRODUCT` can still burn a holder's tokens.

**Provenance.** Halborn recommended `onlyRole()` or an equivalent modifier on
`burn`. SuperHedge marked HAL-06 SOLVED and shipped commit 120bb62, which adds
`BURNER_ROLE`, grants it to `product`, and gates `burn` with
`onlyRole(BURNER_ROLE)`. This reduction has no AccessControl import, so
`onlyRole` is a local modifier that reverts with `missing role`. One model
adjustment: the PoC sets `owner = msg.sender` and `Exploit` deploys `SHToken`,
so granting the role to the deployer (or adding `onlyOwner`) would leave the
attacker as the burner. The real constructor takes an explicit `product`
address. `Exploit`'s `new SHToken()` passes no product and is left unchanged, so
the patched token grants `BURNER_ROLE` to `PRODUCT` (`0xBEEF`). `mint` stays
unrestricted; that is not this finding. `SHTokenFixed` is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe.sol](patch/src/test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe.sol);
[test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe_patch.sol](test/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_bob_burns_alice` (control, original code) | PASS: Alice's balance is 0 and the BURNED marker holds 10 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `missing role`; token and marker deploys roll back |
| `test_patched_productBurnsAndOthersCannot` (functionality) | PASS: Bob's burn reverts and Alice keeps 10; `PRODUCT` burns 4 and Alice holds 6 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `SHToken`. "Go to the fix" stops on the `onlyRole` check that
reverts with `missing role`.

## How to reproduce

```bash
cd 52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe_exp
forge test -vv
```

`test_exploit_bob_burns_alice` asserts Alice's balance is 0. `test_control_only_owner_burns` asserts the third-party burn reverts and she keeps 10.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52313-hal-06-anyone-can-burn-shtoken-from-other-users-halborn-supe.md
- Halborn report: SuperHedge v1 Core
