# KittenSwap: `votingReward` not set on `Gauge` traps all swap fees

> **Vulnerability classes:** vuln/dos · vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the fee-claim block of `Gauge.notifyRewardAmount()` is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md -->

## Root cause

The `Gauge` contract never sets `votingReward` during initialization and exposes no setter, so it stays `address(0)`. When `notifyRewardAmount()` claims the pair's swap fees and reaches the forwarding call, it invokes a function on a zero-code address, which reverts and permanently blocks fee distribution. The vulnerable block, reproduced verbatim:

```solidity
        (claimed0, claimed1) = IPair(address(lpToken)).claimFees();
        (address _token0, address _token1) = IPair(address(lpToken)).tokens();
        if (claimed0 > 0) {
            IERC20(_token0).approve(address(votingReward), claimed0);
    @>      votingReward.notifyRewardAmount(_token0, claimed0);
```

`votingReward` is declared with the `IVotingReward` type but is assigned nowhere — the constructor sets only `lpToken`, and no `setVotingReward`-style function exists. Because Solidity guards this high-level external call with an `extcodesize` check on the target, every call to the codeless `address(0)` reverts, taking the whole `notifyRewardAmount()` transaction (including the `claimFees()` that already moved fees to the gauge) down with it.

## Why it's exploitable here

The failure needs no attacker — it triggers on the protocol's own reward-distribution flow:

1. Swap fees accrue in the pair; in the reproduction `100e18` of `token0` fees are available to be claimed.
2. Anyone calls `Gauge.notifyRewardAmount()`. It runs `claimFees()`, pulling the `100e18` into the gauge, and enters the `claimed0 > 0` branch.
3. The verbatim line `votingReward.notifyRewardAmount(_token0, claimed0)` calls `address(0)` — the `extcodesize` check fails and the call reverts.
4. The entire transaction rolls back: the `100e18` of claimed fees is never forwarded and stays trapped in the pair. Distribution stays broken for every future call until an entirely new `Gauge` implementation is deployed, at which point the accrued split among depositors may already have shifted — an unfair distribution.

## Attack path

```mermaid
flowchart TD
  S0["Enter fee distribution function"]
  S1["votingReward never initialized"]
  S2["Call to address(0) reverts"]
  S3["Distribution never completes"]
  S4["Fees stay locked in pair"]
  H["100e18 swap fees permanently trapped from depositors"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3…`:

1. **L140** — Enter fee distribution function: The gauge's `notifyRewardAmount()` entrypoint runs, claiming the pair's accrued swap fees so they can be forwarded on to the voting-reward contract.
2. **L150** — votingReward never initialized: Root cause: `votingReward` was never set on init and has no setter, so it stays `address(0)`; the gauge approves this zero-code address before calling it.
3. **L151** — Call to address(0) reverts: The gauge invokes `notifyRewardAmount()` on the `address(0)` votingReward, a high-level call to a codeless address that reverts and aborts the distribution.
4. **L153** — Distribution never completes: Because the forwarding call reverts, execution never reaches this closing brace; the whole transaction rolls back and no swap fees are ever forwarded.
5. **L156** — Fees stay locked in pair: Every `notifyRewardAmount()` attempt reverts identically, so the claimed swap fees remain stuck in the pair until an entirely new `Gauge` is deployed.
6. **L157** — Harm: 100e18 rewards trapped: The driver accrues `100e18` of swap fees, then shows every distribution call reverts, permanently trapping depositors' rewards inside the pair.

## Fix

**Set votingReward on Gauge initialization.** The `Gauge` constructor now assigns `votingReward`
instead of leaving it `address(0)`. The patched file adds a minimal `VotingReward` double for it to
point at (appended after the `Exploit`, so no line moves). The fee-claim block (only its `@>` comment
is reworded), the storage layout, the constructor's arguments and the gauge's interface are unchanged.

```diff
     IERC20 public lpToken;
-    IVotingReward public votingReward; // never set on init, no setter -> address(0)
+    IVotingReward public votingReward; // FIX: set on initialization (constructor below)
 
     constructor(address _lpToken) {
         lpToken = IERC20(_lpToken);
-        // NOTE (root cause): votingReward is NOT assigned here, and the contract
-        //                    exposes no setter, so it remains address(0) forever.
+        // FIX: set votingReward on initialization, so it is never address(0)
+        votingReward = IVotingReward(address(new VotingReward()));
     }
```

```solidity
contract VotingReward {
    address public immutable gauge;
    mapping(address => uint256) public rewards; // token => fees received for voters

    constructor() {
        gauge = msg.sender;
    }

    function notifyRewardAmount(address token, uint256 amount) external {
        require(msg.sender == gauge, "NotGauge");
        MiniToken(token).transferFrom(msg.sender, address(this), amount);
        rewards[token] += amount;
    }
}
```

**Why it stops the exploit.** The harm came from the forwarding call
`votingReward.notifyRewardAmount(_token0, claimed0)` hitting the codeless `address(0)` and reverting.
With the fix it reaches the `VotingReward`, which pulls the 100e18 of claimed fees from the gauge.
`notifyRewardAmount()` completes, the pair keeps 0 of the fees, and the run's own check that the call
reverted (`require(notifyReverted, ...)`) fails with `notifyRewardAmount did not revert - votingReward call succeeded`.
The whole run is rolled back and the sink records 0 STUCK.

**Provenance.** Pashov Audit Group's recommendation for H-01: set `votingReward` on `Gauge`
initialization ([report](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-06-12.md)).
The report lists a fixes commit (`Kittenswap/contracts@83798b6`), but that repository is not public,
so the shipped change could not be checked. In KittenSwap the `Voter` keeps one voting reward per gauge
(`votingReward[_gauge]`, created through `VotingRewardFactory`) and would hand it to the gauge. This PoC
deploys the gauge with only the LP token, so the patched constructor creates the `VotingReward` itself.
That keeps the PoC's deployment, and every address in it, unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol](patch/src/test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k.sol);
[test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_patch.sol](test/58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_votingReward_not_set_bricks_fee_distribution` (control, original code) | PASS: `notifyRewardAmount()` reverts, 100e18 of fees stay in the pair, 100e18 STUCK recorded |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `votingReward` is a deployed contract; `run()` reverts with `notifyRewardAmount did not revert - votingReward call succeeded`, 0 STUCK recorded; the same 100e18 of fees then leave the pair and reach the `VotingReward` |
| `test_patched_feesForwardedToVotingReward` (functionality) | PASS: fees in both tokens (40e18 and 7e18) are forwarded; a second epoch adds 5e18 (45e18 booked); an empty call is a no-op; only the gauge can notify its `VotingReward` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed gauge. "Go to the fix" stops on the forwarding call that now reaches the `VotingReward`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58208-h-01-votingreward-not-set-on-gauge-pashov-audit-group-none-k_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **accrue 100e18 of swap fees, then show every `notifyRewardAmount()` call reverts, leaving the fees permanently stuck in the pair**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).
