# KittenSwap — `RebaseReward` fails because of incorrect token handling

> **Vulnerability classes:** fot-slippage · specific-token-type · reward-theft

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/58065-…sol](test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.md -->
<!-- date: 2025-06 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/governance` · `sector/options` · `sector/token` · `severity/high` · genome: `fot-slippage` · `specific-token-type`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — early claimer drains all Kitten rewards; non-Kitten incentives locked forever |
| **Protocol** | KittenSwap — `RebaseReward.getRewardForTokenId` / `incentivize` |
| **Vulnerable code** | `veKitten.deposit_for(_tokenId, reward)` for every reward token, not only Kitten |
| **Bug class** | Wrong token handling / reward accounting |
| **Finding** | Pashov Audit Group — KittenSwap 2025-06-12 · #58065 |
| **Report** | [KittenSwap-security-review_2025-06-12.md](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.md) |
| **Fix** | Override `incentivize` to Kitten-only, or transfer non-Kitten rewards as the actual token |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `notifyRewardAmount` only accepts Kitten, but `incentivize` accepts any token.
2. On claim, every reward token's share is deposited as Kitten via `deposit_for`.
3. Equal-weight user1 claims 50% Kitten + 50% Other-as-Kitten = 100% of Kitten.
4. User2's claim reverts (no Kitten left); Other tokens stay stuck in RebaseReward.

## Vulnerable code

```solidity
if (reward > 0) {
    veKitten.deposit_for(tokenId, reward); // @> VULN: always Kitten
}
```

## Root cause

Reward accounting is multi-token, but the payout path is single-token (Kitten lock into ve). Non-Kitten incentives inflate the Kitten claim amount.

## Preconditions

- At least two ve token IDs with positive RebaseReward weight.
- Someone calls `incentivize` with a non-Kitten token.
- Kitten is notified as the official reward.

## Attack walkthrough

1. Deposit equal weight for tokenId1 and tokenId2.
2. Incentivize 1e18 OTHER; notify 1e18 Kitten.
3. Claim for tokenId1 → locks 1e18 Kitten (all of it).
4. Claim for tokenId2 reverts; OTHER remains locked in the contract.

## Diagrams

```mermaid
sequenceDiagram
  participant U1 as User1
  participant U2 as User2
  participant RR as RebaseReward
  participant VE as VotingEscrow
  U1->>RR: incentivize OTHER 1e18
  Note over RR: notify Kitten 1e18
  U1->>RR: getRewardForTokenId 1
  RR->>VE: deposit_for Kitten 0.5 plus 0.5
  Note over VE: tokenId1 locked = 1e18 all Kitten
  U2->>RR: getRewardForTokenId 2
  RR-->>U2: revert no Kitten left
```

## Impact

Honest voters lose their Kitten rebase; non-Kitten incentives are permanently stuck; ve balances are unfairly inflated for early claimers.

## Fix

**Accept only Kitten in RebaseReward.incentivize.** `incentivize` gets the same check
`notifyRewardAmount` already has, `require(token == address(kitten), "only kitten")`. That is the
only code change (plus its doc comment): the storage layout, the interface and the payout loop in
`getRewardForTokenId` are as before. This is the behaviour KittenSwap's deployed `RebaseReward`
has: a non-Kitten `incentivize` reverts with `NotKitten()`.

```diff
-    /// @dev Anyone can incentivize with ANY token — not overridden in RebaseReward.
-    ///      Real code also checks a whitelist; for the bug any non-Kitten token suffices.
+    /// @dev Anyone can incentivize, but only with Kitten — overridden like notifyRewardAmount,
+    ///      because _getReward pays every reward out as Kitten through deposit_for.
     function incentivize(address token, uint256 amount) external {
+        require(token == address(kitten), "only kitten");
         require(amount > 0, "zero");
         _addReward(token);
         MockERC20(token).transferFrom(msg.sender, address(this), amount);
```

**Why it stops the exploit.** The double payout needs a non-Kitten reward entry: user1's 0.5e18
share of the 1e18 OTHER incentive was paid out through `deposit_for` as Kitten, on top of their
0.5e18 Kitten share. With the fix, `incentivize(OTHER, 1e18)` reverts with `only kitten`, so no OTHER
entry exists and every reward that `deposit_for` pays out really is Kitten. The run reverts and
nothing is locked. Building the same state step by step on the patched code (the OTHER incentive
refused, 1e18 Kitten notified), each equal voter gets 0.5e18 Kitten locked and `RebaseReward` is
left with 0 Kitten and 0 OTHER.

**Provenance.** Pashov's first recommendation: override `incentivize()` in `RebaseReward` to allow
only Kitten (the alternative was to pay each token out in its own token). The report names a fixes
review commit (`Kittenswap/contracts` `83798b6`), but that repository is not public, and the
deployed implementation (`0xdcb9…0214` on HyperEVM, behind the
[RebaseReward proxy](https://hyperevmscan.io/address/0xDd002E8DF80ccB7A8964BFef6e15ee36D414fC36)
that `Voter.rebaseReward()` returns) is not verified. Calling `incentivize` on the live proxy
shows what shipped: WHYPE reverts with `NotKitten()` before any transfer, Kitten passes the check
and reaches `transferFrom`. The patch writes that check in the PoC's own
`require(..., "only kitten")` style.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol](patch/src/test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol);
[test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling_patch.sol](test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_rebaseRewardBrokenRewards` (control, original code) | PASS: tokenId 1 locks all 1e18 Kitten, tokenId 2 gets 0, 1e18 OTHER stuck in `RebaseReward` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `only kitten`; nothing locked, no OTHER in `RebaseReward`; the same state built step by step pays 0.5e18 Kitten to each voter |
| `test_patched_kittenIncentivesStillPaidProRata` (functionality) | PASS: a 2e18 Kitten incentive plus 2e18 notified Kitten are paid 1e18 / 3e18 to 1:3 voters, nothing left behind |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new check in `incentivize`, where
the OTHER incentive reverts.

## Sources

- [AuditVault #58065](https://github.com/Auditware/AuditVault/blob/main/findings/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.md)
- [Pashov KittenSwap 2025-06-12](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)
- Reduced from Kittenswap/contracts review commit `65c8bdd` (report-quoted `_getReward` / `deposit_for` path)
