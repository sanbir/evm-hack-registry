# Rubicon — Migration can underpay users via price manipulation

> **Vulnerability classes:** spot-price · price-manipulation · fot-slippage

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio_exp.sol](test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.md -->
<!-- date: 2023-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — V2Migrator.migrate has no slippage guard; inflated BathV2 rate can mint 0 shares and enable drain |
| **Protocol** | [Rubicon](https://rubicon.finance) |
| **Bug class** | spot-price · price-manipulation · fot-slippage |
| **Finding** | Code4rena 2023-04-rubicon · #48953 · H-14 · reporter **0xNineDec** |
| **Report** | [code4rena.com/reports/2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.md) |
| **Status** | Confirmed. Reproduced as a standalone local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

migrate redeems V1 then mints V2 with no minOut; low-liquidity exchangeRate inflation rounds victim to 0 shares.

---

## The vulnerable code

See synthetic `test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.sol` (`@> VULN` markers).

**Fix:** Require min shares out / simulate redeem and bind underlying received.

---

## Root cause

migrate redeems V1 then mints V2 with no minOut; low-liquidity exchangeRate inflation rounds victim to 0 shares.

---

## Preconditions

Protocol deployed with the vulnerable code paths from the Code4rena contest.

---

## Attack walkthrough

See PoC `run()` and [output.txt](output.txt).

---

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Protocol
    User->>Protocol: trigger vulnerable path
    Protocol->>Protocol: hit @> VULN line
    Protocol-->>User: harm realized
```

---

## Impact

V2Migrator.migrate has no slippage guard; inflated BathV2 rate can mint 0 shares and enable drain

---

## Taxonomy

- `genome: spot-price · price-manipulation · fot-slippage`
- `severity/high` · `platform/code4rena`

---

## Fix

**Bound the value a migration may lose by simulating a redeem of the minted V2 shares.** After
minting BathV2, `migrate()` values the shares it received at the current exchange rate and
reverts with `migrate: SLIPPAGE` if they are worth less than 99% of the underlying withdrawn
from BathV1. One constant is added; the storage layout, the `migrate(BathV1)` interface and
BathV2 are unchanged.

```diff
 contract V2Migrator {
     mapping(address => address) public v1ToV2Pools;
-
+    uint256 public constant MAX_SLIPPAGE_BPS = 100; // FIX: a migration may lose at most 1% of the underlying
     function setPool(address v1, address v2) external {
...
         underlying.approve(bathTokenV2, amountWithdrawn);
-        // @> VULN: mint has no minSharesOut — inflated exchangeRate can mint 0 shares
-        require(BathV2(bathTokenV2).mint(amountWithdrawn) == 0, "migrate: MINT FAILED"); // @> VULN
-        // FIX: require(shares >= minOut) or redeem-simulation slippage bound.
-
+        // FIX: after the mint, simulate redeeming the minted V2 shares and bound what the migration may lose
+        require(BathV2(bathTokenV2).mint(amountWithdrawn) == 0, "migrate: MINT FAILED");
+        uint256 redeemable = (BathV2(bathTokenV2).balanceOf(address(this)) * BathV2(bathTokenV2).exchangeRateStored()) / 1e18;
+        require(redeemable >= (amountWithdrawn * (10_000 - MAX_SLIPPAGE_BPS)) / 10_000, "migrate: SLIPPAGE");
         BathV2 v2 = BathV2(bathTokenV2);
         v2.transfer(msg.sender, v2.balanceOf(address(this)));
```

**Why it stops the exploit.** The attacker mints 1 wei of BathV2 and donates 100e18 TEST, so the
victim's 100e18 mint rounds down to 0 shares. With the fix, `migrate()` sees that those 0 shares
redeem for 0 TEST, below the 99e18 floor, and reverts with `migrate: SLIPPAGE`. The revert rolls
back the whole run: the victim keeps its 100e18 BathV1 position, BathV2 has no shares, and the
attacker ends with the 100e18 + 1 wei it started with. The bound is on value lost, not only on
zero shares: a smaller 20e18 donation that leaves the victim 4 of 5 shares (worth 96e18) also
reverts.

**Provenance.** The warden's recommendation (Code4rena 2023-04 Rubicon, H-14): simulate the
underlying the user would get by redeeming the minted BathV2 right after migrating, and check it
against a slippage bound. Rubicon acknowledged the finding without a fix
([issue #497](https://github.com/code-423n4/2023-04-rubicon-findings/issues/497)), and
`V2Migrator.sol` in [RubiconDeFi/rubi-protocol-v2](https://github.com/RubiconDeFi/rubi-protocol-v2/blob/master/contracts/V2Migrator.sol)
still has no bound. The recommendation lets the user choose the slippage; that would change the
`migrate(IBathToken)` signature the PoC's victim calls, so the patch fixes the bound at 1%
(`MAX_SLIPPAGE_BPS = 100`) and keeps the interface. A caller-supplied minimum is the same check
with a value the caller picks.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.sol](patch/src/test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.sol);
[test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio_patch.sol](test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_migrationPriceManip` (control, original code) | PASS: the victim mints 0 BathV2 shares; the attacker redeems the pool, 200e18 + 1 wei for its 100e18 + 1 wei outlay |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `migrate: SLIPPAGE`; the victim keeps 100e18 BathV1, the attacker gains nothing |
| `test_patched_partialInflationAlsoReverts` (20e18 donation, 4% loss) | PASS: `migrate()` reverts with `migrate: SLIPPAGE` |
| `test_patched_honestMigrationStillWorks` (functionality) | PASS: 100e18 migrates 1:1 into an empty pool; 33e18 migrates at rate 1.1 into 30e18 shares; both redeem back in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed migrator. "Go to the fix" stops on the slippage check that reverts
after the 0-share mint.

---

## Sources

- [AuditVault finding #48953](https://github.com/Auditware/AuditVault/blob/main/findings/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.md)
- [Code4rena report 2023-04-rubicon](https://code4rena.com/reports/2023-04-rubicon)
- Repo@commit: [code-423n4/2023-04-rubicon](https://github.com/code-423n4/2023-04-rubicon) · contracts migrator + CToken mintFresh
