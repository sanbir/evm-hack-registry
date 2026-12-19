# Flayer: a wrapped shutdown quorum pays 20646 ether on a 1 ether sale

> **Vulnerability classes:** vuln/arithmetic/overflow

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 20646.851990532126 ETH paid to one holder. The sale proceeds were 1 ETH |
| **Vulnerable contract** | `CollectionShutdown.start` |
| **Attacker EOA** | `0x0000000000000000000000000000000000041741` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `uint88` downcast of quorum votes |

## TL;DR

`CollectionShutdown` stores quorum as `uint88(totalSupply * 50 / 100)`. With denomination 9 and `totalSupply = 0.6190 ether * 10**9`, the check against `MAX_SHUTDOWN_TOKENS` still passes, but the cast wraps. `claim` divides the 1 ether sale by that tiny quorum and transfers 20646851990532126875611 wei. A full-width quorum pays exactly 1 ether.

## Background

Sherlock's August 2024 Flayer contest, issue 146, reported by araj and others. `MAX_SHUTDOWN_TOKENS` is `4 ether` and `SHUTDOWN_QUORUM_PERCENT` is 50. Collection tokens are minted as `tokenIds * 1 ether * 10**denomination`. The judging write-up uses `0.6190 ether * 10**9`, which is under the cap and above `type(uint88).max / 2`.

## The vulnerable code

```solidity
if (totalSupply > MAX_SHUTDOWN_TOKENS * 10 ** collectionToken.denomination()) revert TooManyItems();
// @> VULN: uint88(newQuorum) wraps 0.3095 ether * 10**9 down to about 1.5e22, and claim divides by that
quorumVotes = uint88(totalSupply * SHUTDOWN_QUORUM_PERCENT / ONE_HUNDRED_PERCENT);
```

The claim then does:

```solidity
amount = availableClaim * claimableVotes / (quorumVotes * ONE_HUNDRED_PERCENT / SHUTDOWN_QUORUM_PERCENT);
```

`quorumVotes` is 14990178654931275218944. The holder is the whole supply, `availableClaim` is 1 ether, and `amount` is 20646851990532126875611 wei.

## Root cause

`uint88` cannot hold half of `0.6190 ether * 10**9`. The explicit cast truncates instead of reverting. Every later division by quorum inflates the payout by about the ratio of the true quorum to the wrapped one.

## Preconditions

- The collection token's denomination is 9.
- Total supply is `0.6190 ether * 10**9`, which is below `4 ether * 10**9`.
- The holder starts shutdown, the shutdown is executed, and the sale credits 1 ether of claimable proceeds.
- The shutdown contract holds 30000 ether, which is what the PoC deals in so the inflated transfer can succeed.

## Attack walkthrough

1. The holder approves and calls `start`. The supply check passes.
2. `uint88(...)` stores 14990178654931275218944 instead of `0.3095 ether * 10**9`.
3. The holder's votes are above that wrapped quorum, so execution is allowed.
4. `execute` sees a different full-width quorum and writes the same wrapped value again.
5. `claim` divides 1 ether of sale proceeds by the wrapped quorum.
6. The holder receives 20646.851990532126 ether. The contract is left with `30000 ether` minus that amount.

## Diagrams

```mermaid
flowchart TD
    A["Denomination 9 and supply 0.6190 ether times 10 to the 9"] --> B["start casts half the supply to uint88"]
    B --> C["VULN stores about 1.5e22 instead of 3.095e26"]
    C --> D["execute keeps the wrapped quorum"]
    D --> E["claim divides the 1 ether sale by the wrapped quorum"]
    E --> F["The holder is paid 20646.85 ether"]
    B --> G["Control stores the quorum in uint256"]
    G --> H["Control pays exactly 1 ether"]
```

## Impact

The holder is paid 20646851990532126875611 wei out of a pot that only received 1 ether from the sale. The other 20545.85 ether is other users' ETH sitting in `CollectionShutdown`. The control stores the quorum without the cast and the same claim returns exactly 1 ether, leaving 29999 ether in the contract.

## Remediation

Store `quorumVotes` in a type that can hold `MAX_SHUTDOWN_TOKENS * 10**denomination / 2`. The judging note suggests `uint96` is still tight at denomination 9 and `uint256`, or a revert when the value does not fit, is the safe fix. The same cast in `execute` has to go as well.

## Fix

**Store the shutdown quorum at full width.** `quorumVotes` is a `uint256`. `start` and `execute` assign half the supply with no `uint88` cast, and `claim` still divides the sale by `quorumVotes * 100 / 50`. The variable already occupied its own slot ahead of `shutdownVotes`, so the later slots stay put. `start`, `execute`, and `claim` keep the same arguments; the public getter now returns `uint256`. `CollectionShutdownFixed` is unchanged.

```diff
     CollectionToken public collectionToken;
     Eth public eth;
-    uint88 public quorumVotes;
+    uint256 public quorumVotes;
     uint256 public shutdownVotes;

     function start(address) external {
         uint totalSupply = collectionToken.totalSupply();
         if (totalSupply > MAX_SHUTDOWN_TOKENS * 10 ** collectionToken.denomination()) revert TooManyItems();
-        // @> VULN: uint88(newQuorum) wraps 0.3095 ether * 10**9 down to about 1.5e22, and claim divides by that
-        quorumVotes = uint88(totalSupply * SHUTDOWN_QUORUM_PERCENT / ONE_HUNDRED_PERCENT);
+        // Full width: a uint88 cast wraps 0.3095 ether * 10**9 down to about 1.5e22, and claim would divide by that.
+        quorumVotes = totalSupply * SHUTDOWN_QUORUM_PERCENT / ONE_HUNDRED_PERCENT;
         uint userVotes = collectionToken.balanceOf(msg.sender);

         uint newQuorum = collectionToken.totalSupply() * SHUTDOWN_QUORUM_PERCENT / ONE_HUNDRED_PERCENT;
         if (quorumVotes != newQuorum) {
-            quorumVotes = uint88(newQuorum);
+            quorumVotes = newQuorum;
         }
```

**Why it stops the exploit.** The holder still passes the supply cap and still escrows `619000000000000000000000000` votes. `start` stores `309500000000000000000000000`. `execute` recomputes that same half, so the old cast branch does not run. `claim` would pay exactly 1 ether of the 1 ether sale. `Exploit.run` still requires the wrapped quorum `14990178654931275218944`, so that check reverts with `wrapped` and the whole run rolls back. The shutdown pot stays at 30000 ether and the attacker's balance stays 0.

**Provenance.** Sherlock judging issue 146 is sponsor-confirmed and marked Will Fix. Its mitigation is to store `quorumVotes` in a type that can hold the value, and the example it gives is `uint92`. `uint92` holds the `start` cap (half of `4 ether * 10**9` is `2e27`; `uint92` max is about `4.95e27`). `execute` refreshes the quorum from the live `totalSupply` with no cap, so `uint92` wraps once that supply passes about 10 denomination-9 tokens, and `uint96` wraps once it passes about 160. That is the same limit the Remediation section already names. The contest tree and the public `CollectionShutdown.sol` mirror still cast to `uint88`, and issue 146 links no fix commit, so this patch uses `uint256` for both assignments.

**Verified with Foundry.** The patched copy is
[patch/src/test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete.sol](patch/src/test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete.sol).
[test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete_patch.sol](test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wrapped_quorum_pays_20646_ether` (control, original code) | PASS: quorum `14990178654931275218944`, paid `20646851990532126875611` wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `wrapped`; attacker balance 0, pot stays `30000 ether` |
| `test_patched_fullQuorumPaysTheSale` (honest shutdown) | PASS: supply `0.6190 ether * 10**9` stores quorum `309500000000000000000000000` and pays `1 ether` (pot left `29999 ether`); a `2 ether` supply stores quorum `1 ether` and pays `1 ether` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed shutdown. "Go to the fix" stops on the `start` assignment that stores the full quorum.

## How to reproduce

```bash
cd 41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete_exp
forge test -vv
```

`test_exploit_wrapped_quorum_pays_20646_ether` asserts the wrapped quorum and the 20646.85 ether payout. `test_control_full_quorum_pays_the_1_ether_sale` asserts a 1 ether claim. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete.md
- Sherlock judging issue 146: https://github.com/sherlock-audit/2024-08-flayer-judging/issues/146
- Blamed lines: `CollectionShutdown.sol` `start` and `claim`
