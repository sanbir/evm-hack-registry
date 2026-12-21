# Blueberry — 1000 USDC is bridged to the legacy Hyperliquid address

> **Vulnerability classes:** vuln/bridge/missing-validation · vuln/logic/wrong-condition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and_exp.sol](test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.md -->
<!-- date: 2025-03 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `deposit` sends **1000 USDC** to `0x2222...2222`. Token index 200's system address receives **0** |
| **Protocol** | Blueberry `VaultEscrow` |
| **Vulnerable code** | `deposit` transfers to `HYPERLIQUID_SPOT_BRIDGE` |
| **Bug class** | Cross-VM transfer uses a retired recipient |
| **Finding** | Pashov Audit Group — Blueberry, 12 March 2025 · id 61456 / H-03 |
| **Report** | [Blueberry-security-review_2025-03-12.md](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-03-12.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.md) |
| **Status** | Reported against the legacy spot bridge constant. Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`VaultEscrow.deposit` is how a vault moves USDC from the EVM side onto HyperCore. It transfers the amount to the constant `0x2222222222222222222222222222222222222222`. Hyperliquid replaced that single spot bridge with a per-token system address: first byte `0x20`, and the token index in the low bytes. For token index 200 that address is `0x20000000000000000000000000000000000000C8`.

A deposit of **N = 1000 USDC** (1_000_000_000 base units, 6 decimals) credits the legacy address with 1000 USDC. The index-200 address stays at 0. The escrow balance goes to 0, so the tokens have left the vault and landed on the wrong side of the bridge.

The fixed `deposit` computes `address(uint160((uint256(0x20) << 152) | 200))` and transfers the same 1000 USDC there. The legacy address receives 0.

## Vulnerable code

```solidity
/// @notice The address of the hyperliquid spot bridge, used for sending tokens to L1.
address public constant HYPERLIQUID_SPOT_BRIDGE = 0x2222222222222222222222222222222222222222;

function deposit(uint64 amount) external {
    // @> VULN: legacy bridge, not the token-index system address 0x2000...00c8
    token.transfer(HYPERLIQUID_SPOT_BRIDGE, amount);
}
```

The replacement used by the control:

```solidity
function systemAddress(uint64 tokenIndex) public pure returns (address) {
    return address(uint160((uint256(0x20) << 152) | uint256(tokenIndex)));
}

function deposit(uint64 amount) external {
    token.transfer(systemAddress(200), amount);
}
```

`systemAddress(200)` equals `0x20000000000000000000000000000000000000C8`. The other side of the bridge is modeled as that address's ERC-20 balance. No live HyperCore node is required.

## Attack walkthrough

1. The escrow is minted **1000 USDC**.
2. `deposit(1_000_000_000)` runs.
3. `transfer` sends the full amount to `HYPERLIQUID_SPOT_BRIDGE`.
4. `balanceOf(0x2222...2222)` is 1000 USDC.
5. `balanceOf(0x2000...00C8)` is 0.
6. The escrow balance is 0.

Control: the same mint and `deposit` credit `0x2000...00C8` with 1000 USDC and leave the legacy address at 0.

## Diagrams

```mermaid
flowchart TD
  A["Escrow holds 1000 USDC"] --> B["deposit is called with that amount"]
  B --> C["transfer uses the legacy 0x2222 constant"]
  C --> D["0x2222 receives 1000 USDC"]
  D --> E["Token index 200 at 0x2000...00C8 stays at 0"]
```

## Impact

**1000 USDC** leaves the escrow and is credited to the retired spot bridge. The HyperCore system address for token index 200 receives nothing, so the cross-VM deposit does not arrive on the account the current docs name. The fixed function delivers that same 1000 USDC to `0x2000...00C8`.

## Remediation

Stop using `0x2222222222222222222222222222222222222222`. Transfer each token to the system address whose first byte is `0x20` and whose remaining bytes encode that token's index, which for index 200 is `0x20000000000000000000000000000000000000C8`.

## Sources

- [AuditVault finding 61456](https://github.com/Auditware/AuditVault/blob/main/findings/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.md)
- [Pashov Blueberry security review, 12 March 2025](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-03-12.md)
- HyperCore system-address rule, as cited by the finding: first byte `0x20`, token index in the low bytes. Index 200 is `0x20000000000000000000000000000000000000C8`.

### Taxonomy

- `severity/high`
- `vuln/bridge/missing-validation` · `vuln/logic/wrong-condition`

## Fix

**Send deposits to the token-index system address.** `VaultEscrow.deposit` now transfers to `assetSystemAddr()`, which returns `address(uint160(0x2000000000000000000000000000000000000000) | uint160(TOKEN_INDEX))`. For this reduction `TOKEN_INDEX` is 200, so the recipient is `0x20000000000000000000000000000000000000C8`. `deposit(uint64)` is unchanged. `TOKEN_INDEX` and `assetSystemAddr()` are constants/pure helpers, so the `token` storage slot is unchanged. This is the fix Blueberry shipped ([commit 75f880ff](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/75f880ff70b3e28cd4a20b6454a67042f6599ca9)).

```diff
     Token public token;
+    uint64 public constant TOKEN_INDEX = 200;
 
     constructor(Token token_) {
         token = token_;
     }
 
+    /// @notice System address for this token: first byte 0x20, index in the low bytes.
+    function assetSystemAddr() public pure returns (address) {
+        uint160 base = uint160(0x2000000000000000000000000000000000000000);
+        return address(base | uint160(TOKEN_INDEX));
+    }
+
     function deposit(uint64 amount) external {
-        // @> VULN: legacy bridge, not the token-index system address 0x2000...00c8
-        token.transfer(HYPERLIQUID_SPOT_BRIDGE, amount);
+        // FIX: send to the token-index system address, not the legacy 0x2222 bridge
+        token.transfer(assetSystemAddr(), amount);
     }
```

**Why it stops the exploit.** The run mints 1000 USDC (`1_000_000_000` base units) into the escrow and calls `deposit`. The transfer now credits `0x2000...00C8`. `balanceOf(0x2222...2222)` stays 0, so `run()` reverts with `legacy did not receive N` and the mint is rolled back. An honest `deposit(1_000_000_000)` on a freshly minted escrow credits `0x2000...00C8` with 1000 USDC, leaves the legacy address at 0, and empties the escrow.

**Provenance.** Pashov H-03 recommended transferring each token to its HyperCore system address ([Blueberry security review, 12 March 2025](https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-03-12.md)). Blueberry shipped that in [commit 75f880ff](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/75f880ff70b3e28cd4a20b6454a67042f6599ca9) (PR #7): `deposit` calls `assetSystemAddr()`, implemented as `uint160 base = uint160(0x2000000000000000000000000000000000000000); return address(base | uint160(_assetIndex));`. The protocol also removed `HYPERLIQUID_SPOT_BRIDGE` and pointed `withdraw`'s `sendSpot` at the same helper. This patch keeps the unused constant and has no `withdraw`; the constructor still takes only `Token`, and index 200 is the constant the finding names.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.sol](patch/src/test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and.sol); [test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and_patch.sol](test/61456-h-03-incorrect-erc20-transfer-implementation-between-evm-and_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sends_N_to_the_legacy_bridge` (control, original code) | PASS: 1000 USDC on `0x2222...2222`, `0x2000...00C8` at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `legacy did not receive N`; legacy, core, and escrow balances stay 0 |
| `test_patched_depositSendsToTokenSystemAddress` (functionality) | PASS: `deposit(1_000_000_000)` credits `0x2000...00C8` with 1000 USDC; legacy stays 0; escrow is empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed escrow. "Go to the fix" stops on the `deposit` transfer that now uses `assetSystemAddr()`.
