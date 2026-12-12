# RebaseReward deposits the wrong token on claim

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: AuditVault finding 58205 -->

## Root cause

RebaseReward.getReward always calls veKitten.deposit_for (depositing KITTEN) regardless of the reward token, so a non-Kitten (token0) reward is paid out as Kitten while 100e18 of token0 stays locked in the contract forever.

```solidity
        uint256 reward = rewardOf[token];
        rewardOf[token] = 0;
        if (reward > 0) {
            veKitten.deposit_for(_tokenId, reward); // @> VULN (this line)
```

## Why it's exploitable here

RebaseReward.getReward always calls veKitten.deposit_for (depositing KITTEN) regardless of the reward token, so a non-Kitten (token0) reward is paid out as Kitten while 100e18 of token0 stays locked in the contract forever.

## Attack path

```mermaid
flowchart TD
  S0["Step"]
  S1["Vulnerable line"]
  S2["Step"]
  S3["Step"]
  S4["Step"]
  H["RebaseReward.getReward always calls veKitten.deposit_for (de"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L71** — Step: Executes `function incentivize(address token, uint256 amount) external {`
2. **L81** — Vulnerable line: Executes `veKitten.deposit_for(_tokenId, reward);`
3. **L82** — Step: Executes `emit ClaimReward(_period, _tokenId, token, _owner);`
4. **L91** — Step: Executes `contract Exploit {`
5. **L92** — Step: Executes `address internal constant SINK = 0x000000000000000000000000000000000000D00d;`
6. **L96** — Step: Executes `MiniToken public token0;`

## Fix

**Accept only KITTEN in RebaseReward.incentivize().** `incentivize()` now requires the reward token to be KITTEN, the only token `getReward()` can pay out, because it always calls `veKitten.deposit_for`. `getReward()` itself is unchanged apart from its comment, and so are the storage layout and the interface. This is the behaviour KittenSwap shipped: the live `RebaseReward` proxy on HyperEVM ([0xDd00…fC36](https://hyperevmscan.io/address/0xDd002E8DF80ccB7A8964BFef6e15ee36D414fC36), the address `Voter.rebaseReward()` returns) rejects a non-Kitten incentive with `NotKitten()`.

```diff
-    /// @notice Anyone can add rewards of ANY whitelisted token here.
+    /// @notice Anyone can add rewards here, but only in KITTEN (the only token getReward pays out).
     function incentivize(address token, uint256 amount) external {
+        require(token == address(kitten), "RebaseReward: only KITTEN"); // FIX: reject rewards getReward cannot pay
         IERC20(token).transferFrom(msg.sender, address(this), amount);
         rewardOf[token] += amount;
     }
@@
         uint256 reward = rewardOf[token];
         rewardOf[token] = 0;
         if (reward > 0) {
-            veKitten.deposit_for(_tokenId, reward); // @> VULN: always deposits KITTEN regardless of `token`, so a non-Kitten reward is paid out as Kitten while the real token stays locked
+            veKitten.deposit_for(_tokenId, reward); // deposits KITTEN; incentivize() now only accepts KITTEN, so `token` is always KITTEN here
             emit ClaimReward(_period, _tokenId, token, _owner);
         }
     }
```

**Why it stops the exploit.** The attack books a 100 token0 reward through `incentivize(token0, 100e18)` and then claims it, so `getReward()` deposits 100 of the contract's KITTEN for the tokenId while the 100 token0 stays stuck in `RebaseReward`. With the fix, `incentivize` reverts with `RebaseReward: only KITTEN` before any token0 moves or any reward is booked, and `run()` reverts with it. The 100 KITTEN stays in `RebaseReward`, the escrow is credited nothing, no token0 is locked and the harm probe receives 0 (100e18 on the original code).

**Provenance.** Pashov Audit Group ([KittenSwap review, C-01](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)) recommended overriding `incentivize()` to allow only Kitten, or making `_getReward()` pay other tokens correctly. The report's fixes review commit (Kittenswap/contracts `83798b6`) is in a private repository, and the implementation behind the live proxy (`0xdcb9efb0339e13c8febe85b13d6270175f770214`) is not verified, so the shipped code could not be read. An `eth_call` to the live proxy shows what shipped: `incentivize(WHYPE, 1e18)` reverts with `NotKitten()` before any transfer, while `incentivize(KITTEN, 1e18)` passes the check and only fails later in `transferFrom` (no allowance). The patch applies the same Kitten-only check as a `require` string, since the synthetic contract has no custom errors.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol](patch/src/test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol); [test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling_patch.sol](test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_rebaseReward_wrongToken` (control, original code) | PASS: 100 KITTEN deposited for the token0 reward, 100 token0 locked in `RebaseReward` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RebaseReward: only KITTEN`; 100 KITTEN stays in `RebaseReward`, 0 locked for the tokenId, 0 token0 locked or booked |
| `test_patched_kittenRewardStillDepositedForTokenId` | PASS: a 50 KITTEN incentive is booked and claimed; tokenId 7 is credited 50 KITTEN in the escrow and the reward is cleared |
| `test_patched_nonKittenIncentiveRejected` | PASS: a direct 10 token0 incentive reverts; the sender keeps its token0, nothing lands in `RebaseReward` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the new `require` in `incentivize()`, which reverts for token0.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58205-c-01-rebasereward-fails-because-of-incorrect-token-handling_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
