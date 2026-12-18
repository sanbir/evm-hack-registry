# ParaSpace — [H-04] Anyone can prevent themselves from being liquidated

> **Vulnerability classes:** genome/liquidation-logic · genome/oracle-freshness · missing access control

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/lending` · `sector/nft` · `sector/oracle` · genome: `liquidation-logic` · `oracle-freshness` · `reentrancy-guard`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — permissionless `removeFeeder` strips keepers; NFT liquidations DoS |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `NFTFloorOracle.removeFeeder` — no `onlyRole(DEFAULT_ADMIN_ROLE)` |
| **Bug class** | Missing access control on privileged oracle admin |
| **Finding** | Code4rena 2022-11-paraspace · #15977 (H-04) · reporter **xiaoming90** |
| **Report** | [2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Comment says owner-only; modifier is only `onlyWhenFeederExisted`.
2. Anyone removes all feeders → no one can `setPrice` (UPDATER_ROLE revoked).
3. Liquidations that need a live floor TWAP fail — underwater NFT debt stays open.

---

## The vulnerable code

```solidity
function removeFeeder(address _feeder) external onlyWhenFeederExisted(_feeder) {
    _removeFeeder(_feeder); // @> VULN: missing onlyRole(DEFAULT_ADMIN_ROLE)
    // FIX: onlyRole(DEFAULT_ADMIN_ROLE) on removeFeeder
}
```

---

## Root cause

Existence check is not authorization. Feeder removal is a privileged configuration change left open to the world.

---

## Diagrams

```mermaid
sequenceDiagram
    participant A as Anyone
    participant O as NFTFloorOracle
    participant L as liquidateERC721
    A->>O: removeFeeder(keeper)
    Note over O: no admin role check
    O-->>O: feeders empty, UPDATER revoked
    L->>O: getPrice / feeder required
    O-->>L: revert / blocked
```

---

## Impact

A borrower near liquidation (or a competitor) can repeatedly strip feeders, blocking `liquidateERC721` until admins re-add keepers — free option on recovery / protocol insolvency risk.

## Remediation

`onlyRole(DEFAULT_ADMIN_ROLE)` on `removeFeeder`.

## Fix

**Restrict NFTFloorOracle.removeFeeder to the oracle admin.** `removeFeeder` gets
`onlyRole(DEFAULT_ADMIN_ROLE)` in place of `onlyWhenFeederExisted`; the existence check still
runs inside `_removeFeeder`. This is the fix ParaSpace shipped
([paraspace-core commit 780ff79](https://github.com/parallel-finance/paraspace-core/commit/780ff7944f04fa55a6bb4e01ef2ffbb10f805983)).
The PoC's oracle also had to stop making its deployer the admin (see Provenance). No storage
variable or function signature changes; `ADMIN` is a constant.

```diff
     bytes32 public constant UPDATER_ROLE = keccak256("UPDATER_ROLE");
     bytes32 public constant DEFAULT_ADMIN_ROLE = 0x00;
-
+    address public constant ADMIN = address(0xAD); // FIX: the admin is named explicitly (ParaSpace: initialize(_admin)), not whoever deploys
     mapping(bytes32 => mapping(address => bool)) private _roles;
 
     constructor(address _asset, address initialFeeder, uint128 _expirationPeriod) {
         asset = _asset;
         expirationPeriod = _expirationPeriod;
-        _roles[DEFAULT_ADMIN_ROLE][msg.sender] = true;
+        _roles[DEFAULT_ADMIN_ROLE][ADMIN] = true;
         _addFeeder(initialFeeder);
 
     /// @notice Allows owner to remove feeder.
     /// @param _feeder feeder to remove
-    function removeFeeder(address _feeder) external onlyWhenFeederExisted(_feeder) {
-        _removeFeeder(_feeder); // @> VULN: missing onlyRole(DEFAULT_ADMIN_ROLE) - anyone can strip feeders
+    function removeFeeder(address _feeder) external onlyRole(DEFAULT_ADMIN_ROLE) {
+        _removeFeeder(_feeder); // existence is still checked by _removeFeeder (onlyWhenFeederExisted)
         // FIX: onlyRole(DEFAULT_ADMIN_ROLE) on removeFeeder
     }
```

**Why it stops the exploit.** The attack is one call, `removeFeeder(0xFEED)` from an account
with no role, which empties the feeder list and revokes the keeper's `UPDATER_ROLE`. With the fix
that call reverts with `missing role` before `_removeFeeder` runs. The oracle keeps its 1 feeder,
the feeder can still `setPrice`, and `liquidateERC721` still goes through.

**Provenance.** The Code4rena recommendation was to add `onlyRole(DEFAULT_ADMIN_ROLE)` to
`removeFeeder`. ParaSpace confirmed the issue and shipped commit 780ff79 ("fix: nftOracle remove
feeder invalid access"), which swaps `onlyWhenFeederExisted` for that modifier. The patch takes
only this change; the same commit's batch `removeFeeders`, the zero-price check in `getPrice` and
the `_removeFeeder` index bookkeeping are separate issues. One model adjustment: the PoC's reduced
oracle gave `DEFAULT_ADMIN_ROLE` to its constructor's `msg.sender`, and the `Exploit` deploys the
oracle itself, so the attacking contract was in fact the admin and the modifier alone would not
stop it. The real oracle grants the role to the explicit `_admin` argument of `initialize`, not
to whoever deploys it. The `Exploit`'s constructor call passes no admin and is left unchanged, so
the patched oracle grants the role to a named `ADMIN` constant (`0xAD`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as.sol](patch/src/test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as.sol);
[test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as_patch.sol](test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the non-admin call strips the only feeder, `UPDATER_ROLE` is revoked and `liquidateERC721` reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `missing role`; 1 feeder kept with `UPDATER_ROLE`, a new price (90 ETH) is set and liquidation succeeds |
| `test_patched_adminCanRemoveFeeder` (admin flow) | PASS: the deployer and the feeder get `missing role`; `ADMIN` removes the feeder and revokes its role; removing it again reverts with `feeder not exist` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on `removeFeeder`, whose admin check
reverts the call.

## Sources

- [AuditVault #15977](https://github.com/Auditware/AuditVault/blob/main/findings/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/NFTFloorOracle.sol`
