# apDAO: claiming NFTs before auction creation cuts the floor the owner is paid

> **Vulnerability classes:** `vuln/defi/sandwich-attack`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Owner is paid 10 WETH instead of 100. The attacker redeems 90 WETH |
| **Vulnerable contract** | `Auction.createAuction` reading `Treasury.realFloorValue` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Floor price is backing divided by a float that claim() can inflate |

## TL;DR

An auction lists at `treasury.realFloorValue()`, which is `(backing + backingLoanedOut) / float`. `claim()` mints `remainingClaimable` NFTs and increases `float` without adding backing. Before creation the treasury holds 100 WETH against a float of 1, so the floor is 100. The attacker claims 9 NFTs first. Float becomes 10 and the floor becomes 10. The auction lists at 10. With no bidders, settlement pays the owner 10 WETH. The attacker redeems the 9 NFTs for the remaining 90 WETH. Skipping the claim pays the owner the full 100.

## The vulnerable code

```solidity
uint256 value_ = (backing_ + backingLoanedOut_) / float_; // @> VULN
_mint(msg.sender, remainingClaimable); // @> VULN
uint256 currentRFV = treasury.realFloorValue(); // @> VULN
```

Settlement then calls `redeemItem`, which reads the same floor again, so both the listed price and the cash the owner receives are the diluted number.

## Root cause

`float` is the circulating NFT count and it is writable by `claim()` in the same window the auction reads it. More NFTs with the same backing means a lower redemption price for the NFT already being auctioned. The new NFTs are claims on the backing the owner no longer receives.

## Preconditions

- Treasury backing is 100 WETH and float starts at 1 (the NFT about to be auctioned).
- The attacker has `remainingClaimable` of 9.
- No higher bid replaces the floor redemption. The report's second path is exactly an auction with no bidders.

## Attack walkthrough

1. `realFloorValue` is 100 WETH.
2. `claim` mints 9 NFTs. `floatSupply` becomes 10. The floor is 10 WETH.
3. `createAuction` stores `currentRFV` of 10.
4. `settle` redeems one NFT at the live floor and forwards 10 WETH to the owner.
5. The attacker redeems 9 NFTs at 10 WETH each and receives 90 WETH. The treasury is empty.

## Diagrams

```mermaid
flowchart TD
    A["Floor is 100 WETH over a float of 1"] --> B["Attacker claims 9 NFTs and float becomes 10"]
    B --> C["createAuction reads the live floor of 10"]
    C --> D["Settlement pays the owner 10 WETH"]
    D --> E["Attacker redeems the 9 NFTs for the remaining 90 WETH"]
```

## Impact

The NFT owner is underpaid by 90 WETH on a 100 WETH floor. That 90 WETH is what the attacker's newly claimed NFTs redeem for. A creation that is not front-run pays the owner the full 100 WETH.

## Fix

**Lock claim() while an NFT is queued or on auction.** The treasury gets two appended state
variables, `auctionHouse` and `claimsLocked`. Only the auction house can set the flag. It turns
the flag on when the owner's NFT is committed to the auction and off at the end of `settle()`,
and `claim()` reverts while it is on. The floor formula, the existing storage layout and every
existing function signature stay as they were; the only new functions are the two setters.

```diff
     mapping(address => uint256) public nftOf;
+    address public auctionHouse; // FIX: the auction house allowed to lock claims (appended state)
+    bool public claimsLocked; // FIX: true while an NFT is queued or on auction
 
+    function setAuctionHouse() external {
+        require(auctionHouse == address(0), "auction house set"); // FIX: one-time wiring
+        auctionHouse = msg.sender;
+    }
+
+    function setClaimsLocked(bool locked) external {
+        require(msg.sender == auctionHouse, "only auction house"); // FIX
+        claimsLocked = locked;
+    }
+
     function claim() external {
+        if (claimsLocked) revert("claims locked during auction"); // FIX: float cannot grow while an NFT is being auctioned
         uint256 remainingClaimable = claimable[msg.sender];
         claimable[msg.sender] = 0;
         _mint(msg.sender, remainingClaimable); // @> VULN: frontrun mint raises float and cuts the floor
-        // FIX: reject claim() while an auction is being priced, or snapshot float first
     }
 
         originalOwner = _owner;
+        _treasury.setAuctionHouse(); // FIX: wire the treasury to this auction house
+        _treasury.setClaimsLocked(true); // FIX: the owner's NFT is queued, so claims stay locked until settlement
     }
 
     function settle() external {
         uint256 redeemedValue = treasury.redeemItem(apdaoId); // pays the depressed floor
         require(weth.transfer(originalOwner, redeemedValue), "owner");
         ownerReceived = redeemedValue;
+        treasury.setClaimsLocked(false); // FIX: auction settled, claims open again
     }
```

**Why it stops the exploit.** The attack needs `claim()` to raise `float` from 1 to 10 after the
owner's NFT is up for auction and before the auction reads the floor. With the fix that claim
reverts with `claims locked during auction`, and the whole `run()` is rolled back: no NFTs are
minted, `float` stays 1, the floor stays 100 WETH, the treasury keeps all 100 WETH and the
attacker redeems nothing. An honest auction lists and settles at the full 100 WETH, and claims
work again right after settlement.

**Provenance.** Pashov's recommendation is to disallow claiming between `_createAuction()` and
settlement. The report itself points out that this leaves the frontrun open when the queue is
empty and the auction is created directly, and a claim placed in front of the creating
transaction is also outside that window. The patch therefore starts the lock earlier, when the
NFT is committed to the auction (in this model, when the `Auction` listing for the owner's NFT is
deployed), and ends it at settlement as recommended. The report lists a fixes-review commit
(`a1d5172`) in `0xHoneyJar/apdao-contracts`, but that repository is not public and no public fix
or verified redeploy was found, so the shipped fix could not be checked.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low.sol](patch/src/test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low.sol);
[test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low_patch.sol](test/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_frontrun_pays_owner_10_and_attacker_90` (control, original code) | PASS: listed at 10 WETH, owner paid 10, attacker redeems 90 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `claims locked during auction`; float stays 1, floor 100 WETH, treasury keeps 100 WETH, attacker holds 0 |
| `test_patched_auctionPaysFullFloorThenClaimsReopen` (functionality) | PASS: listed at 100 WETH, a claim during the auction reverts, owner is paid 100, the 9 NFTs can be claimed after settlement |
| `test_patched_onlyAuctionHouseControlsLock` (functionality) | PASS: only the wired auction house can toggle the lock; the wiring cannot be redone |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `claim()` check that now reverts.

## How to reproduce

```bash
cd 44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44395-c-01-frontrunning-the-auction-creation-and-settlement-to-low.md
- Report: https://github.com/pashov/audits/blob/master/team/md/apDAO-security-review_2024-10-03.md
- Blamed lines: `Auction` `currentRFV = treasury.realFloorValue()`, `Treasury` `(backing + backingLoanedOut) / float`, and `claim` `_mint(msg.sender, remainingClaimable)`, as quoted in that review
