# Teahouse: the first management fee is charged since 1970

> **Vulnerability classes:** `vuln/logic/fee-calculation` · `vuln/data/uninitialized`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45706-management-fee-for-the-first-time-will-be-way-larger-than-it.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1304.073801061980755698 TEA fee shares minted on a 1000 TEA deposit. The fair same-block fee is 0 |
| **Vulnerable contract** | `TeaVaultAmbient._collectManagementFee` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | Fee clock left at its zero default |

## TL;DR

`lastCollectManagementFee` is not set when the vault opens. The first collection uses `block.timestamp - 0`. At unix time `1784893842`, a 1 percent fee mints `1304073801061980755698` shares against a `1000e18` deposit. The same block measured from `openedAt` charges zero. Initializing the clock in the constructor charges zero as well.

## Background

Zokyo's 25 September 2024 Teahouse review. The report shows `_collectManagementFee` in `TeaVaultAmbient.sol` and says `lastCollectedManagementFee` must start at `block.timestamp`. The comment in the finding is `10000 * td`, so this reduction uses management fee `10000` and `FEE_MULTIPLIER` of `1_000_000`. The playground warps the whole replay to `1784893842`, which is the same value the forge test uses.

## The vulnerable code

```solidity
uint256 timeDiff = block.timestamp - lastCollectManagementFee; // @> VULN: lastCollect is 0, so timeDiff is the unix timestamp
// FIX: initialize lastCollectManagementFee = block.timestamp when the vault opens.
if (timeDiff > 0) {
    unchecked {
        uint256 feeTimesTimediff = feeConfig.managementFee * timeDiff;
        uint256 denominator = FEE_MULTIPLIER * SECONDS_IN_A_YEAR > feeTimesTimediff ? FEE_MULTIPLIER * SECONDS_IN_A_YEAR - feeTimesTimediff : 1;
        collectedShares = _mulDivUp(totalSupply, feeTimesTimediff, denominator);
    }
}
```

## Root cause

A storage variable that means "last time we charged" defaults to zero. The first subtraction is then the unix timestamp, not the time since the vault started taking deposits. The fee shares are minted to the manager and dilute everyone who deposited in that first interval.

## Preconditions

- The vault is constructed with `initClock = false`.
- A depositor mints 1000 shares in the open block.
- The block timestamp is `1784893842`. `openedAt` is that same timestamp.

## Attack walkthrough

1. Deposit 1000 shares. `openedAt` equals the block timestamp. The fee clock is still 0.
2. `collect` calls `_collectManagementFee`.
3. `timeDiff` is `1784893842`.
4. `feeTimesTimediff` is `10000 * 1784893842`.
5. Rounding up against the year denominator mints `1304073801061980755698` shares.
6. `fairFee`, which subtracts `openedAt`, is 0. The manager's TEA balance equals the minted fee.

## Diagrams

```mermaid
flowchart TD
    A["Vault opens and the fee clock stays 0"] --> B["Depositor receives 1000 shares"]
    B --> C["VULN timeDiff is the unix timestamp"]
    C --> D["Fee is 10000 times that timestamp"]
    D --> E["Mint is larger than the whole deposit"]
    E --> F["Manager receives 1304.07 shares and the fair fee is 0"]
```

## Impact

The manager receives more fee shares than the depositor's entire position, in the same block the vault opened. Depositors are diluted immediately. A vault that sets the clock in the constructor mints zero shares for that same collection. The control test constructs with `initClock = true` and asserts `collect` returns 0.

## Remediation

Set `lastCollectManagementFee = block.timestamp` in the constructor, or at the end of initialization, before the first deposit.

## Fix

**Collect the management fee before every deposit mints shares.** The patched `deposit()` calls
`collect()` before `_mint`; `collect()` changes from `external` to `public` so it can be called
internally (same ABI). Nothing else changes: storage layout, the fee formula and the constructor
are as before. The in-code `FIX:` comment in `_collectManagementFee` is updated to describe this fix.

```diff
     function deposit() external {
+        collect(); // FIX: collect the fee before totalSupply changes; on an empty vault it charges 0 and starts the clock
         _mint(msg.sender, DEPOSIT); // @beat:deposit
     }
 
-    function collect() external returns (uint256 collectedShares) {
+    function collect() public returns (uint256 collectedShares) {
         collectedShares = _collectManagementFee(); // @beat:collect
         if (collectedShares > 0) _mint(MANAGER, collectedShares);
         lastCollectManagementFee = block.timestamp;
     }
 
     function _collectManagementFee() internal view returns (uint256 collectedShares) {
         uint256 timeDiff = block.timestamp - lastCollectManagementFee; // @> VULN: lastCollect is 0, so timeDiff is the unix timestamp
-        // FIX: initialize lastCollectManagementFee = block.timestamp when the vault opens.
+        // FIX: deposit() collects first, so this first runs with totalSupply 0 (fee 0) and then the clock is set.
```

**Why it stops the exploit.** The attack needs the first collection to run against real shares
while the clock is still 0. With the fix, that first collection happens inside `deposit()` before
any share exists: `timeDiff` is still `1784893842`, but `_mulDivUp(0, ...)` is 0, and `collect()`
then sets `lastCollectManagementFee` to the deposit's block. The exploit's own `collect()` in the
same block sees `timeDiff = 0` and returns 0, so `require(feeMinted > 1000 ether)` reverts with
`fee exceeds the deposit`. The manager receives 0 TEA instead of `1304.073801061980755698`.

**Provenance.** This is how Teahouse resolved the finding. Its fix commit
[bae68d6](https://github.com/TeahouseFinance/TeaVaultAmbient/commit/bae68d68e3080471f1d6e1d516c27a0f2cd2c1eb)
only adds the comment "Charge 0 management fee and initialize lastCollectManagementFee in the first
deposit": the audited `deposit()`
([commit 63a4cc6, L240](https://github.com/TeahouseFinance/TeaVaultAmbient/blob/63a4cc601e9f23cf2ff882f04e289acf40e78eed/contracts/TeaVaultAmbient.sol#L240))
already calls `_collectManagementFee()` before minting, and that function is documented "must be
called every time before totalSupply changed". This PoC's reduced `deposit()` mints without that
call; the patch restores it. Zokyo's recommendation (and the Remediation above) is to set
`lastCollectManagementFee = block.timestamp` when the vault opens; that would also stop this run,
but it is not the code Teahouse shipped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it.sol](patch/src/test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it.sol);
[test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it_patch.sol](test/45706-management-fee-for-the-first-time-will-be-way-larger-than-it_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_first_fee_exceeds_the_deposit` (control, original code) | PASS: `feeMinted: 1304073801061980755698` on a 1000 TEA deposit |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fee exceeds the deposit`; the same deposit and collect mint 0 fee shares, the manager holds 0 TEA and the depositor holds the whole 1000 TEA supply |
| `test_patched_feeAccruesFromFirstDeposit` (fee still works) | PASS: a vault left empty for 30 days charges 0 at the first deposit and starts the clock there; one year later the 1% fee is `10101010101010101011` shares |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `collect()` call that `deposit()`
now makes before minting.

## How to reproduce

```bash
cd 45706-management-fee-for-the-first-time-will-be-way-larger-than-it_exp
forge test -vv
```

The test warps to `1784893842`. `test_first_fee_exceeds_the_deposit` logs `feeMinted: 1304073801061980755698` and asserts it exceeds 1000 ether. `test_control_initialized_clock_charges_zero` asserts a zero collection. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45706-management-fee-for-the-first-time-will-be-way-larger-than-it.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-09-25-Teahouse.md
- Blamed function: `TeaVaultAmbient._collectManagementFee`, as quoted in the finding.
