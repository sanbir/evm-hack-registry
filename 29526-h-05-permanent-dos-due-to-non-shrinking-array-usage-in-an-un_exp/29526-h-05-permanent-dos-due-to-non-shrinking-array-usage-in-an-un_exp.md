# NextGen — Permanent DoS due to non-shrinking array in unbounded loops

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.md -->
<!-- date: 2023-10 -->

**AuditVault taxonomy:** lang/solidity · platform/code4rena · severity/high · sector/nft · genome: unbounded-loop · permanent

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — spam bids inflate `auctionInfoData`; `claimAuction` OOGs permanently |
| **Protocol** | NextGen |
| **Bug class** | Non-shrinking bid array + unbounded loops in claim/highest-bid |
| **Finding** | Code4rena 2023-10-nextgen H-05 · #29526 |
| **Report** | https://code4rena.com/reports/2023-10-nextgen |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.md) |
| **Status** | Audit finding — sample+extrapolate gas PoC |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

`participateToAuction` only pushes bids; arrays never shrink. `returnHighestBid` / `claimAuction` iterate the full array. Enough dust bids make claim OOG → permanent auction DoS.

**HARM:** extrapolated `claimAuction` gas at REAL_N bids exceeds block gas limit.

---

## Root cause

Unbounded growing bid array used in unbounded loops.

## Preconditions

Open auction; attacker can bid with increasing dust amounts.

## Attack walkthrough

Push SAMPLE bids → measure claim gas → extrapolate to REAL_N → require > 30M.

## Diagrams

```mermaid
flowchart TD
    A["Attacker spam participateToAuction"] --> B["auctionInfoData grows"]
    B --> C["claimAuction after end"]
    C --> D["returnHighestBid O n loop"]
    C --> E["refund loop O n"]
    D --> F{"gas > block limit?"}
    F -->|Yes| G["claim permanently DoSd"]
```

## Impact

Auction cannot be claimed; NFT and bids stuck.

## Fix

**Keep only the highest bid per token and refund the outbid bidder at once.** `participateToAuction`
stops pushing every bid onto `auctionInfoData`: it stores the new highest bid and bidder in two
mappings appended after the existing state, and sends the previous leader's bid back right away.
`returnHighestBid`, `returnHighestBidder` and `claimAuction` then read those two values instead of
looping over the bids. No state variable is moved or removed (`auctionInfoData` stays, unused), and
every external function keeps its signature. This is the design NextGen shipped in its auction
contract ([NextGenAuctions.sol](https://github.com/6529-Collections/nextgen/blob/73c09d1c07e405ddb9ccdd462283ab98ea68f903/smart-contracts/NextGenAuctions.sol)).

```diff
     mapping(uint256 => auctionInfoStru[]) public auctionInfoData;
     mapping(uint256 => bool) public auctionClaim;
+    // FIX: keep one highest bid per token (as NextGenAuctions does): O(1) to read and update
+    mapping(uint256 => uint256) public auctionHighestBid;
+    mapping(uint256 => address) public auctionHighestBidder;
 
@@
             msg.value > returnHighestBid(_tokenid) && block.timestamp <= minter.getAuctionEndTime(_tokenid)
                 && minter.getAuctionStatus(_tokenid) == true
         );
-        auctionInfoStru memory newBid = auctionInfoStru(msg.sender, msg.value, true);
-        auctionInfoData[_tokenid].push(newBid); // @> VULN: array only grows; never shrinks on cancel/claim
-        // FIX: bound max bids per token / compact cancelled bids / use mapping+heap
+        address prevBidder = auctionHighestBidder[_tokenid];
+        uint256 prevBid = auctionHighestBid[_tokenid];
+        // FIX: record only the new highest bid instead of pushing every bid onto a growing array
+        auctionHighestBid[_tokenid] = msg.value;
+        auctionHighestBidder[_tokenid] = msg.sender;
+        if (prevBidder != address(0)) {
+            // FIX: refund the outbid bidder now, so claimAuction has no list of losers to loop over
+            (bool success,) = payable(prevBidder).call{value: prevBid}("");
+            emit Refund(prevBidder, _tokenid, success, msg.value);
+        }
     }
 
     // get highest bid
     function returnHighestBid(uint256 _tokenid) public view returns (uint256) {
-        uint256 index;
-        if (auctionInfoData[_tokenid].length > 0) {
-            uint256 highBid = 0;
-            for (uint256 i = 0; i < auctionInfoData[_tokenid].length; i++) { // @> VULN: unbounded loop over never-shrinking array
-                if (auctionInfoData[_tokenid][i].bid > highBid && auctionInfoData[_tokenid][i].status == true) {
-                    highBid = auctionInfoData[_tokenid][i].bid;
-                    index = i;
-                }
-            }
-            if (auctionInfoData[_tokenid][index].status == true) {
-                return highBid;
-            } else {
-                return 0;
-            }
-        } else {
-            return 0;
-        }
+        return auctionHighestBid[_tokenid]; // FIX: O(1) read, no loop over the bids
     }
 
     function returnHighestBidder(uint256 _tokenid) public view returns (address) {
-        uint256 highBid = 0;
-        uint256 index;
-        for (uint256 i = 0; i < auctionInfoData[_tokenid].length; i++) {
-            if (auctionInfoData[_tokenid][i].bid > highBid && auctionInfoData[_tokenid][i].status == true) {
-                highBid = auctionInfoData[_tokenid][i].bid;
-                index = i;
-            }
-        }
-        if (auctionInfoData[_tokenid][index].status == true) {
-            return auctionInfoData[_tokenid][index].bidder;
-        } else {
-            revert("No Active Bidder");
-        }
+        address bidder = auctionHighestBidder[_tokenid]; // FIX: O(1) read, no loop over the bids
+        require(bidder != address(0), "No Active Bidder");
+        return bidder;
     }
@@
         address highestBidder = returnHighestBidder(_tokenid);
-        for (uint256 i = 0; i < auctionInfoData[_tokenid].length; i++) {
-            if (
-                auctionInfoData[_tokenid][i].bidder == highestBidder && auctionInfoData[_tokenid][i].bid == highestBid
-                    && auctionInfoData[_tokenid][i].status == true
-            ) {
-                gencore.safeTransferFrom(ownerOfToken, highestBidder, _tokenid);
-                (bool success,) = payable(owner()).call{value: highestBid}("");
-                emit ClaimAuction(owner(), _tokenid, success, highestBid);
-            } else if (auctionInfoData[_tokenid][i].status == true) {
-                (bool success,) = payable(auctionInfoData[_tokenid][i].bidder).call{
-                    value: auctionInfoData[_tokenid][i].bid
-                }("");
-                emit Refund(auctionInfoData[_tokenid][i].bidder, _tokenid, success, highestBid);
-            } else {}
-        }
+        // FIX: outbid bidders were already refunded in participateToAuction; no loop over the bids
+        gencore.safeTransferFrom(ownerOfToken, highestBidder, _tokenid);
+        (bool success,) = payable(owner()).call{value: highestBid}("");
+        emit ClaimAuction(owner(), _tokenid, success, highestBid);
     }
```

**Why it stops the exploit.** The attack works by making the bid list long: every dust bid adds an
entry, and `claimAuction` (plus `returnHighestBid`, which every new bid also calls) walks the whole
list. With the fix a bid overwrites two storage slots and nothing is appended, so the list never
grows. Replaying the same 40 dust bids, `bidCount` stays 0 and `run()` reverts at its own
`require(bidLen == SAMPLE, "inflated")`. On the patched contract `claimAuction` costs 58,817 gas
(measured with the PoC's `measureClaimGas`) after 40 bids and exactly the same after 400, against
about 639,000 gas for 40 bids and an extrapolated 799,050,000 gas for 50,000 bids on the original.

**Provenance.** The finding (Hound's automated report, confirmed by NextGen) names no mitigation and
links no fix commit. NextGen's shipped auction contract, `NextGenAuctions.sol` in
[6529-Collections/nextgen](https://github.com/6529-Collections/nextgen/blob/73c09d1c07e405ddb9ccdd462283ab98ea68f903/smart-contracts/NextGenAuctions.sol),
drops the bid array for `auctionHighestBid`/`auctionHighestBidder`, refunds the previous leader in
`participateToAuction` and settles `claimAuction` without a loop; the patch applies that design to
the PoC's reduced `AuctionDemo`. Three deviations: the new leader is recorded before the refund call
(NextGenAuctions refunds first), the refund keeps the original contract's non-reverting call and
`Refund` event rather than `require(success)` (so a bidder that rejects ETH cannot block later
bids), and NextGenAuctions' minimum increment and end-time extension are left out because they are
not part of this bug.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.sol](patch/src/test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.sol);
[test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un_patch.sol](test/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un_patch.sol)
runs the same `Exploit` against it.

```bash
cd 29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 40 bids in the array; extrapolated claim gas 799,050,000 > 30,000,000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated`; replaying the spam leaves `bidCount` 0 and 40 wei in escrow; claim gas 58,817 at both 40 and 400 bids |
| `test_patched_outbidRefundAndClaimWork` (functionality) | PASS: an outbid 1 ETH bidder is refunded in full, an equal bid is rejected, the claim sends the NFT to the 2 ETH winner and 2 ETH to the owner, a second claim reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed auction. "Go to the fix" stops on the line where a bid now overwrites
the highest bid instead of being appended.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/29526-h-05-permanent-dos-due-to-non-shrinking-array-usage-in-an-un.md)
- Report: https://code4rena.com/reports/2023-10-nextgen
- Reduced source provenance: github.com/code-423n4/2023-10-nextgen@08a56bac smart-contracts/AuctionDemo.sol
