# Liquorice: 67 inflation rounds make a 293 DAI deposit mint 1 share, and the attacker keeps 72.713 DAI

> **Vulnerability classes:** vuln/arithmetic/rounding · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49433-inflation-attack-mixbytes-none-liquorice-markdown.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 72.713 DAI taken from a 293 DAI deposit, about 25 percent. The victim receives 1 wei of shares |
| **Vulnerable contract** | `LendingPool.supply` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Share mint is `amount * totalSupply / totalDeposits` with no virtual offset |

## TL;DR

`borrow()` increases `totalDeposits` without minting shares, so 1 share backs 2 wei. `supply` then mints `amount * totalSupply / totalDeposits`. Each round deposits `2 * totalDeposits - 1` and withdraws the previous total, which is the sequence in the MixBytes report. After 67 rounds the rate is `147573952589676412929`, about 147.57 DAI per share. The victim's 293 DAI deposit rounds down to 1 share. The attacker withdraws half the pool and profits `72713023705161793535` wei, 72.713 DAI. A pool with the report's 1000 wei virtual shares gives the victim about 290 shares and the attacker no profit.

## Background

MixBytes' Liquorice audit, timeline 22 October 2024 through 21 February 2025. Finding 3, "Inflation attack", shows `borrow()` nudging `totalDeposits` while `totalSupply` stays put, then an exponential deposit/withdraw loop. Step 67 in the report reaches an exchange rate of about 147 ether per share. The victim deposits 293 ether and the attacker profits about 25 percent. The recommended mitigation is virtual shares, with 1000 wei named in the report.

## The vulnerable code

```solidity
} else if (virtualShares == 0) {
    // @> VULN: shares round down against totalDeposits / totalSupply with no virtual offset
    shares = amount * totalSupply / totalDeposits;
}
```

`borrow` is the seed:

```solidity
function borrow(uint256 amount) external {
    require(dai.transferFrom(msg.sender, address(this), amount), "pull");
    totalDeposits += amount;
}
```

## Root cause

The share price is `totalDeposits / totalSupply` with a floor on the way in. One extra wei of deposits against one share starts a doubling recurrence. A later depositor whose amount is below two rates receives one share for almost two shares of assets, and the attacker redeems half.

## Preconditions

- The attacker can `supply` and `borrow` against DAI. This run starts from an empty pool.
- The victim holds 293 DAI and deposits after the 67 rounds.
- No virtual shares are configured. The control uses 1000.

## Attack walkthrough

1. `supply(1)` mints 1 share. `borrow(1)` makes `totalDeposits` 2 and leaves `totalSupply` at 1.
2. Sixty-seven times, `supply(2 * totalDeposits - 1)` then `withdraw(old totalDeposits)`. The attacker ends holding 1 share backed by `147573952589676412929` wei.
3. The victim deposits 293 DAI. `293e18 / rate` floors to 1 share.
4. `withdrawAll` pays the attacker's share: half of `rate + 293 DAI`, which is `220286976294838206464` wei.
5. Profit versus the attacker's starting 300 DAI is `72713023705161793535` wei. The victim's DAI balance is 0.
6. The control runs the same 67 rounds with 1000 virtual shares. The victim receives more than 290 shares and the attacker's ending DAI is below the start.

## Diagrams

```mermaid
flowchart TD
    A["supply 1 wei then borrow adds 1 wei of deposits"] --> B["67 rounds of supply 2 times deposits minus 1 and withdraw the old total"]
    B --> C["VULN share mint rounds down and the rate reaches 147.57 DAI"]
    C --> D["Victim deposits 293 DAI and receives 1 share"]
    D --> E["Attacker redeems 1 share for 220.286 DAI"]
    E --> F["Profit is 72.713 DAI"]
    B --> G["Control uses 1000 virtual shares"]
    G --> H["Victim receives about 290 shares and the attacker profits nothing"]
```

## Impact

The victim pays 293 DAI and receives 1 wei of shares. The attacker, who left about 147.57 DAI in the pool, withdraws 220.286 DAI. The difference, 72.713 DAI, is about 24.8 percent of the victim's deposit, matching the report's "approximately 25%". The virtual-share control does not profit.

## Remediation

Mint and burn shares against `totalSupply + VIRTUAL` and `totalDeposits + VIRTUAL`. The report's suggested virtual amount is 1000 wei. This run's control uses that offset.

## Fix

**Price every share mint, burn and redemption against a virtual offset of at least 1000 wei.**
`supply`, `withdraw` and `withdrawAll` always use `totalSupply + virtualShares` and
`totalDeposits + virtualShares`, and the constructor floors `virtualShares` at 1000 wei, so the
raw `amount * totalSupply / totalDeposits` branch is gone. Storage layout and the external
interface are unchanged; the Exploit still deploys the pool with `virtualShares = 0`.

```diff
     constructor(Dai _dai, uint256 _virtualShares) {
         dai = _dai;
-        virtualShares = _virtualShares;
+        virtualShares = _virtualShares < 1000 ? 1000 : _virtualShares; // FIX: offset is never below 1000 wei
     }
 
     function supply(uint256 amount) external returns (uint256 shares) {
         require(dai.transferFrom(msg.sender, address(this), amount), "pull");
         if (totalSupply == 0) {
             shares = amount;
-        } else if (virtualShares == 0) {
-            // @> VULN: shares round down against totalDeposits / totalSupply with no virtual offset
-            shares = amount * totalSupply / totalDeposits;
         } else {
+            // FIX: every mint prices shares against the virtual offset, never the raw ratio
             shares = amount * (totalSupply + virtualShares) / (totalDeposits + virtualShares);
         }
 
     function withdraw(uint256 amount) external returns (uint256 shares) {
         uint256 supplyCache = totalSupply;
         uint256 depositsCache = totalDeposits;
-        if (virtualShares == 0) {
-            shares = (amount * supplyCache + depositsCache - 1) / depositsCache;
-        } else {
-            shares = (amount * (supplyCache + virtualShares) + depositsCache + virtualShares - 1)
-                / (depositsCache + virtualShares);
-        }
+        // FIX: burns use the same virtual offset (rounded up)
+        shares = (amount * (supplyCache + virtualShares) + depositsCache + virtualShares - 1)
+            / (depositsCache + virtualShares);
 
     function withdrawAll() external returns (uint256 assets) {
         uint256 shares = balanceOf[msg.sender];
-        assets = shares * totalDeposits / totalSupply;
+        assets = shares * (totalDeposits + virtualShares) / (totalSupply + virtualShares); // FIX: same offset
```

**Why it stops the exploit.** The attack needs the 1 wei that `borrow()` adds to set the price
of a lone share, so each round can double it. With 1000 virtual shares and 1000 virtual wei
behind every conversion, that wei barely moves the price: the first round's `supply(3)` mints 2
shares instead of 1, and after the same 67 rounds `totalDeposits` is again
147573952589676412929 wei but the attacker holds 146150815107427336184 shares, about 1.01 wei
each. The victim's 293 DAI mints 290174438476562500001 shares instead of 1. The attacker's
`withdrawAll` returns 147573952589676412919 wei, 10 wei less than it put in, so the PoC's
`profit = balance - start` underflows (Panic 0x11) and the run is rolled back: the victim keeps
its 293 DAI.

**Provenance.** MixBytes recommends virtual shares with the OpenZeppelin ERC4626 formula and
1000 wei. The report marks the finding fixed in Liquorice commit `14b837f`, but the
`Liquorice-HQ/contracts` repository is not public, so the shipped code could not be checked. The
patch applies the recommendation: it removes the raw-ratio branches, applies the same offset in
`withdrawAll` as OpenZeppelin does in every conversion (the PoC's own virtual-share control leaves
`withdrawAll` raw), and floors the offset in the constructor so a deployment cannot switch it
off with 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49433-inflation-attack-mixbytes-none-liquorice-markdown.sol](patch/src/test/49433-inflation-attack-mixbytes-none-liquorice-markdown.sol);
[test/49433-inflation-attack-mixbytes-none-liquorice-markdown_patch.sol](test/49433-inflation-attack-mixbytes-none-liquorice-markdown_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_inflated_rate_takes_72_ether_from_victim` (control, original code) | PASS: rate 147573952589676412929, victim minted 1 share, attacker profit 72713023705161793535 wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic(0x11); victim keeps 293 DAI, attacker keeps 300 DAI, pool empty |
| `test_patched_sameRoundsGiveVictimFairShares` (same rounds, no PoC asserts) | PASS: attacker holds 146150815107427336184 shares, victim 290174438476562500001, attacker ends at 299999999999999999990 wei |
| `test_patched_supplyAndWithdrawStillWork` (pool still works) | PASS: supply, interest via `borrow`, partial `withdraw` and `withdrawAll` pay the expected amounts within 1000 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the victim's `supply`, which now
mints about 290 shares.

## How to reproduce

```bash
cd 49433-inflation-attack-mixbytes-none-liquorice-markdown_exp
forge test -vv
```

`test_exploit_inflated_rate_takes_72_ether_from_victim` asserts the rate, a 1-share victim mint, and profit `72713023705161793535`. `test_control_virtual_shares_give_victim_about_290` asserts the victim receives more than 290 shares and the attacker ends below the starting balance. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49433-inflation-attack-mixbytes-none-liquorice-markdown.md
- Report: https://github.com/mixbytes/audits_public/blob/master/Liquorice/README.md#3-inflation-attack
