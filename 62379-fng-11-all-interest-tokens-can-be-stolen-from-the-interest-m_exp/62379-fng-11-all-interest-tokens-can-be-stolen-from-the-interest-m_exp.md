# Fungify cToken transfer does not refresh the interest index, so one balance is claimed twice

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/defi/reward-inflation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m.md -->
<!-- date: 2023-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 200 reward tokens leave a market that was funded with 200. One 100 ether cToken balance was entitled to 100. The second 100 is the same rewards claimed again |
| **Vulnerable contract** | `CErc721.supplyInterestStoredInternal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `transfer` moves cTokens and does not set the receiver's `interestIndex` |

```mermaid
flowchart TD
    A["100 ether of cTokens is poked at interestIndex 1e18"] --> B["supplyIndex doubles to 2e18"]
    B --> C["Holder claims 100 using supplyBalance times supplyIndex over interestIndex"]
    C --> D["transfer moves the 100 cTokens and leaves the receiver index at 1e18"]
    D --> E["Receiver claims another 100 and the market is empty"]
    D --> F["Control syncs both indexes before the balance moves"]
    F --> G["Only 100 is paid and 100 stays in the market"]
```

## TL;DR

`supplyInterestStoredInternal` is the quoted view. Accrued interest is

`supplyBalance * supplyIndex / interestIndex - supplyBalance`

with `supplyBalance` taken from the account's current cToken balance. `transfer` adds that balance to the receiver and does not write `interestIndex`.

Both accounts were poked at `1e18`. `supplyIndex` then becomes `2e18`. The holder claims 100 ether. The 100 cTokens are transferred. The receiver's index is still `1e18`, so the same formula pays another 100 ether. The market was seeded with 200 and pays all of it. `drained` is 200 ether.

The fixed `transfer` checkpoints both accounts, including a zero balance, before the tokens move. The receiver's index becomes `2e18`. The second claim pays 0. The holder receives 100 and the market keeps 100.

## The vulnerable code

```solidity
SupplyInterestSnapshot memory supplyInterestSnapshot = supplyInterest[account];
uint256 newInterestAccrued = (supplyBalance * supplyIndex / supplyInterestSnapshot.interestIndex) - supplyBalance; // @> VULN: stale interestIndex pays the same rewards on a transferred balance
return supplyInterestSnapshot.interestAccrued + newInterestAccrued;
```

## Impact

Every fresh account that receives the cTokens can claim the full accrued interest for a period it did not hold them. With a 2x index and a 200 ether reward balance, the attacker takes the entire balance instead of the 100 ether the position earned.

## Fix

**Force an interest claim for sender and receiver before cTokens move.** `transfer` now calls
`claim` for `msg.sender` and for `to` before it changes `accountTokens`, so both accounts'
`interestIndex` is the current `supplyIndex` when the balance moves. `claim` goes from
`external` to `public` so `transfer` can call it; storage layout and the rest of the interface
are unchanged.

```diff
-    function claim(address account) external returns (uint256 owed) {
+    function claim(address account) public returns (uint256 owed) {
         owed = supplyInterestStoredInternal(account);
         supplyInterest[account].interestIndex = supplyIndex;
         supplyInterest[account].interestAccrued = 0;
@@
     function transfer(address to, uint256 amount) external {
+        claim(msg.sender); // FIX: force a claim for sender and receiver before the balance moves,
+        claim(to); // so both interestIndex values are set to the current supplyIndex
         accountTokens[msg.sender] -= amount;
         accountTokens[to] += amount;
-        // Index is intentionally not written. The receiver keeps the old snapshot.
         receiverIndexAfter = supplyInterest[to].interestIndex;
     }
```

**Why it stops the exploit.** The attack needs the receiver to hold 100 ether of cTokens while
its `interestIndex` is still `1e18` and `supplyIndex` is `2e18`. The forced `claim(to)` pays
the empty receiver 0 and sets its index to `2e18` before the tokens arrive, so its own claim
afterwards is `100 * 2e18 / 2e18 - 100 = 0`. Only the holder's legitimate 100 ether is paid
and 100 ether stays in the market. `Exploit.run()` then fails its own check that the receiver
kept the stale index and reverts with `stale index`.

**Provenance.** Hexens' FNG-11 recommends overriding the transfer hook to force a claim of
interest rewards for both sender and receiver, and marks the finding Fixed
([report](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2023-11-06-Fungify.md)).
Fungify's fix commit is not public. Hexens' follow-up review (FNG-20 in the
[November 2023 report](https://github.com/Hexens/Smart-Contract-Review-Public-Reports/blob/84e78849628ca0d9114b66bf886ae11d9e0f8a50/Fungify_Nov23_%28Public%29.pdf))
says normal transfers now update both users' `supplyInterest` snapshot before balances move.
The patch follows the FNG-11 recommendation and pays out through the existing `claim`. Storing
`interestAccrued` without paying would lose interest in this model, because
`supplyInterestStoredInternal` returns 0 once an account's balance is 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m.sol](patch/src/test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m.sol);
[test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m_patch.sol](test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_transfer_double_claims_the_interest_market` (control, original code) | PASS: receiver index stays `1e18`, 200 ether paid, market emptied |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stale index`; the same calls replayed pay 100 ether, receiver index `2e18`, market keeps 100 ether |
| `test_patched_transferSettlesInterestForBothSides` (functionality) | PASS: a transfer without a prior claim pays the sender its 100 ether; the receiver starts at `2e18` and earns 50 ether when the index reaches `3e18` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed market. "Go to the fix" stops on the `claim(to)` call that
refreshes the receiver's index before the cTokens are credited.
