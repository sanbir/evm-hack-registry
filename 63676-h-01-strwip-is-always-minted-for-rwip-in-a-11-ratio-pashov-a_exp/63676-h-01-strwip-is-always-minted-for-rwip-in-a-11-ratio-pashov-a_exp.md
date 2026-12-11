# Aria — stRWIP is always minted for RWIP in a 1:1 ratio

> **Vulnerability classes:** vuln/logic/reward-calculation · reward-theft · reward-accounting

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a_exp.sol](test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `sector/vault` · `platform/pashov` · `reward-calculation` · `reward-theft` · `reward-accounting` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — attacker steals staking rewards belonging to honest stakers |
| **Protocol** | Aria (RWIP / stRWIP staking) |
| **Vulnerable code** | `RWIPStaking.burnTicket` — mints stRWIP 1:1 with ticket RWIP |
| **Bug class** | Fixed-ratio share mint vs variable-rate redeem |
| **Finding** | Pashov Aria security review 2025-05-12 · #63676 |
| **Report** | [Pashov Aria review](https://github.com/pashov/audits/blob/master/team/md/Aria-security-review_2025-05-12.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.md) |
| **Status** | Audit finding — fixed in [PR 51](https://github.com/AriaProtocol/main-contracts/pull/51). Reproduced as a reduced local synthetic. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `burnTicket` always mints stRWIP equal to the ticket's RWIP amount (1:1).
2. `unstake` redeems stRWIP at the live exchange rate `balance / supply`.
3. After rewards inflate the rate, stake → burnTicket → unstake yields more RWIP than deposited.
4. An attacker loops this while honest stakers hold shares and drains their rewards.

---

## The vulnerable code

```solidity
function burnTicket(uint256 id) external {
    Ticket storage t = tickets[id];
    require(t.owner == msg.sender, "owner");
    require(!t.burned, "burned");
    t.burned = true;
    stRWIP.mintShares(msg.sender, t.amount); // @> VULN: 1:1 mint instead of exchange rate
    // FIX: mint shares = amount * supply / assets (with virtual shares offset)
}
```

---

## Root cause

Share issuance ignores the current pool exchange rate. Redemption uses the rate, so newly issued shares capture a free slice of prior rewards.

## Preconditions

- At least one honest staker has burned tickets and holds stRWIP.
- Rewards (or donations) of RWIP sit in the staking contract.
- Attacker can stake, burn tickets, and unstake (hold period set to 0 / elapsed in the real protocol).

## Attack walkthrough

1. Alice stakes 1000 RWIP and burns her ticket → 1000 stRWIP.
2. 500 RWIP rewards are deposited → rate &gt; 1.
3. Bob stakes his balance, burns at 1:1, unstakes at the inflated rate.
4. Repeat; Bob extracts most of the 500 rewards; Alice is left with dust.

## Diagrams

```mermaid
flowchart TD
    A["Alice holds 1000 stRWIP"] --> B["500 RWIP rewards deposited"]
    B --> C["Rate rises above 1:1"]
    C --> D["Bob stake then burnTicket"]
    D --> E["VULN: mint stRWIP 1:1"]
    E --> F["Bob unstake at inflated rate"]
    F --> G["Bob extracts Alice rewards"]
```

---

## Impact

Honest stakers lose essentially all deposited rewards. RWIP staking becomes economically broken for long-term depositors.

## Fix

**Mint stRWIP at the current exchange rate instead of 1:1.** `burnTicket` now mints
`amount * (supply + 1) / (assets + 1)` stRWIP, where `assets` is the RWIP that backs stRWIP: the
contract's balance minus the RWIP still held for unburned tickets (`pendingTicketRWIP`, a new
variable appended after the existing state). `unstake` redeems against the same `assets` with
the same virtual share and asset. The layout of existing variables and the external interface are
unchanged; the new public getter `pendingTicketRWIP` is the only addition.

```diff
     mapping(uint256 => Ticket) public tickets;
     uint256 public nextTicketId;
+    uint256 public pendingTicketRWIP; // FIX: RWIP held for unburned tickets; it does not back stRWIP yet
 
     function stake(uint256 amount) external returns (uint256 id) {
         require(amount > 0, "amt");
         rwip.transferFrom(msg.sender, address(this), amount);
         id = nextTicketId++;
         tickets[id] = Ticket({owner: msg.sender, amount: amount, burned: false});
+        pendingTicketRWIP += amount; // FIX: keep ticketed RWIP out of the exchange rate until burnTicket
     }
 
-    /// @dev Convert ticket → stRWIP. BUG: always 1:1 with ticket amount.
+    /// @dev Convert ticket → stRWIP at the current stRWIP/RWIP exchange rate.
     function burnTicket(uint256 id) external {
         Ticket storage t = tickets[id];
         require(t.owner == msg.sender, "owner");
         require(!t.burned, "burned");
         t.burned = true;
-        // FIX: mint shares = amount * stRWIP.totalSupply() / rwip.balanceOf(address(this))
-        //      (with virtual shares / decimal offset to block first-depositor inflation)
-        stRWIP.mintShares(msg.sender, t.amount); // @> VULN: mints stRWIP 1:1 with ticket RWIP instead of exchange rate
+        // FIX: shares = amount * supply / assets, plus one virtual share and asset (OpenZeppelin ERC4626 offset)
+        uint256 shares = (t.amount * (stRWIP.totalSupply() + 1)) / (rwip.balanceOf(address(this)) - pendingTicketRWIP + 1);
+        pendingTicketRWIP -= t.amount; // FIX: the ticket's RWIP now backs the new shares
+        stRWIP.mintShares(msg.sender, shares); // FIX: mint at the exchange rate, not 1:1
     }
 
-    /// @dev Redeem stRWIP for RWIP at current exchange rate (balance / supply).
+    /// @dev Redeem stRWIP for RWIP at current exchange rate (staked assets / supply).
     function unstake(uint256 shares) external {
         require(shares > 0, "shares");
         uint256 supply = stRWIP.totalSupply();
         require(supply > 0, "supply");
-        uint256 bal = rwip.balanceOf(address(this));
-        uint256 assets = (shares * bal) / supply;
+        uint256 bal = rwip.balanceOf(address(this)) - pendingTicketRWIP; // FIX: unburned tickets are not stRWIP's
+        uint256 assets = (shares * (bal + 1)) / (supply + 1); // FIX: same virtual offset as burnTicket
         stRWIP.burnShares(msg.sender, shares);
         rwip.transfer(msg.sender, assets);
     }
```

**Why it stops the exploit.** The attack needs Bob's ticket to buy shares below the rate they
redeem at. After the 500 RWIP of rewards, 1500 RWIP back Alice's 1000 stRWIP, so Bob's 1000 RWIP
ticket now mints about 666.67 stRWIP instead of 1000, and `unstake` pays those shares back his
1000 RWIP less a wei of rounding. After five loops Bob holds 999.999999999999999995 RWIP, below
his 1000 RWIP start, so the run's `balance - bobStart` underflows and the whole run reverts.
Replaying the same steps on the patched code, Alice redeems 1500.000000000000000004 RWIP: all of
the rewards (plus Bob's rounding dust).

**Provenance.** Pashov's recommendation (H-01): mint stRWIP at the current stRWIP/RWIP exchange
rate, and defend the first-depositor attack this opens with virtual shares and a decimal offset.
Aria fixed the finding in [PR 51](https://github.com/AriaProtocol/main-contracts/pull/51)
("mint stRWIP according to dynamic ratio"), but that repository is not public, so the shipped
code could not be compared. The patch implements the recommendation with OpenZeppelin ERC4626's
virtual share and asset (offset 0, so the first staker still gets 1 stRWIP per RWIP). The PoC's
reduced `RWIPStaking` takes the RWIP in at `stake` but mints only at `burnTicket`, so the
rate must leave out RWIP held for unburned tickets: otherwise a ticket would be priced against its
own deposit, and share holders could redeem RWIP that belongs to tickets not yet burned.
`pendingTicketRWIP` does that for both functions.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.sol](patch/src/test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.sol);
[test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a_patch.sol](test/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_bob_steals_rewards_via_one_to_one_mint` (control, original code) | PASS: Bob ends with 1492.36 RWIP from his 1000, i.e. 492.36 of the 500 RWIP of rewards |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with an arithmetic underflow; replayed step by step, Bob ends with 1000 RWIP less 5 wei and Alice with 1500 RWIP |
| `test_patched_stakeBurnUnstakeAtExchangeRate` (functionality) | PASS: a staker of 300 RWIP at rate 1.5 gets ~200 stRWIP and redeems 300; Alice redeems 1500; a pending 600 RWIP ticket is not redeemable by share holders and returns 600 to its owner |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed staking contract. "Go to the fix" stops on Bob's first
`burnTicket`, where his ticket is priced at 1.5 RWIP per stRWIP.

## Sources

- [AuditVault finding #63676](https://github.com/Auditware/AuditVault/blob/main/findings/63676-h-01-strwip-is-always-minted-for-rwip-in-a-11-ratio-pashov-a.md)
- [Pashov Aria security review 2025-05-12](https://github.com/pashov/audits/blob/master/team/md/Aria-security-review_2025-05-12.md)
- [AriaProtocol/main-contracts PR 51](https://github.com/AriaProtocol/main-contracts/pull/51)
