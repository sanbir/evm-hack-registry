# Paladin Valkyrie — recycled LP liquidity pays the reward token to the caller

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Paladin Valkyrie |
| **Finding** | Cyfrin, AuditVault 61562 |
| **Vulnerable code** | `IncentivizedERC20.transferFrom` → `notifyTransfer` |
| **Harm** | The caller claims 100e18 of the reward token. The LP holder is paid 0. |
| **Chain** | local synthetic |

## TL;DR

`transferFrom` on the incentivized LP notifies the hook, which moves `poolUserLiquidity` from the holder to the recipient. Recycling that LP into the pool manager makes the manager the sole liquidity account. `claim` then pays the manager 100e18 of the reward token, a different token from the LP. A sweep takes that balance to the caller. The control reverts when the recycled LP notifies, and the holder claims the 100e18.

## The vulnerable code

```solidity
function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
    ITokenizedHook(hook).notifyTransfer(poolId, from, to, amount);
    return super.transferFrom(from, to, amount);
}

poolUserLiquidity[id][from] -= amount;
// @> VULN: recycled IncentivizedERC20 liquidity is credited to `to`
poolUserLiquidity[id][to] += amount;
```

The fix rejects `notifyTransfer` when the caller is the incentivized LP.

## Root cause

Liquidity accounting follows the ERC20 transfer with no check that the token is an incentivized LP being parked on a contract that will not keep the rewards. Whoever can call `claim` for the new holder receives the reward token.

## Preconditions

The holder has the whole LP liquidity. The incentive contract holds 100e18 of a separate reward token. No timestamp warp. One block.

## Attack walkthrough

1. 100e18 of RWD is deposited. The pot is not the LP token.
2. The holder is credited with 100e18 of LP liquidity and approves the pool manager.
3. The manager `transferFrom`s the LP. `notifyTransfer` credits the manager and zeroes the holder.
4. `claim` pays 100e18 of RWD to the manager.
5. The caller sweeps it. The holder still holds 0 of the reward token.

## Diagrams

```mermaid
flowchart TD
    A["Holder has the LP and the pot is 100e18 RWD"] --> B["LP transferFrom notifies the hook"]
    B --> C["VULN: poolUserLiquidity moves onto the pool manager"]
    C --> D["claim pays the reward token to the manager"]
    D --> E["Caller sweeps 100e18 RWD and the holder is paid 0"]
```

## Impact

The caller receives 100e18 of the reward token. The LP holder receives 0. The control rejects the recycled token, the liquidity stays with the holder, and the holder is paid the 100e18.

## Remediation

Reject `notifyTransfer` from the incentivized LP, or wrap that token before it is used as liquidity somewhere else.

## Fix

**Wrap `IncentivizedERC20` so recycled LP cannot carry reward rights.** Each `IncentivizedERC20` deploys a transferable `IncentivizedWrapper`. Underlying `transfer` and `transferFrom` succeed only when that wrapper is the sender or the recipient, and both paths notify the hook so wrap and unwrap move `poolUserLiquidity`. After wrap, `claim` for the wrapper succeeds only when the wrapper itself calls it, pays the wrapper, and `claimRewards` pays the wrapper-token holder. `_isWrapper` probes the account with low-level `staticcall`s, so an EOA or a contract without `lp()` is treated as an ordinary holder. `wrapper` is appended on `IncentivizedERC20`. `RewardToken.mint` and `transfer` change from `external` to `public virtual` so the wrapper can override `mint` and `IncentivizedERC20` can override `transfer`. Raw LP can no longer move directly between holders, only through wrap and unwrap. Cyfrin recommended a wrapped version of these tokens; Paladin acknowledged the finding and planned user communication rather than a code change.

```diff
-    function mint(address to, uint256 amount) external {
+    function mint(address to, uint256 amount) public virtual {
         balanceOf[to] += amount;
     }
 
-    function transfer(address to, uint256 amount) external returns (bool) {
+    function transfer(address to, uint256 amount) public virtual returns (bool) {
         return _transfer(msg.sender, to, amount);
     }
 
 contract IncentivizedERC20 is RewardToken {
     address public hook;
     bytes32 public poolId;
+    address public wrapper;
 
     constructor(address hook_, bytes32 id) {
         hook = hook_;
         poolId = id;
+        wrapper = address(new IncentivizedWrapper(address(this)));
     }
 
+    function transfer(address to, uint256 amount) public override returns (bool) {
+        require(msg.sender == wrapper || to == wrapper, "wrap");
+        ITokenizedHook(hook).notifyTransfer(poolId, msg.sender, to, amount);
+        return _transfer(msg.sender, to, amount);
+    }
+
     function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
+        require(from == wrapper || to == wrapper, "wrap");
         ITokenizedHook(hook).notifyTransfer(poolId, from, to, amount);
         return super.transferFrom(from, to, amount);
     }
 }
 
     function claim(bytes32 id, address token, address account, address to) external {
         uint256 liq = poolUserLiquidity[id][account];
         require(liq > 0 && liq == totalLiquidity[id], "holder");
+        if (_isWrapper(account)) {
+            require(msg.sender == account, "wrap");
+            to = account;
+        }
         uint256 amt = rewards[token];
         require(amt > 0, "empty");
         rewards[token] = 0;
         RewardToken(token).transfer(to, amt);
     }
+
+    function _isWrapper(address account) internal view returns (bool) {
+        // Low-level calls: an EOA or a contract without lp() returns no 32-byte word.
+        (bool ok, bytes memory ret) = account.staticcall(abi.encodeWithSignature("lp()"));
+        if (!ok || ret.length != 32) return false;
+        address underlying = address(uint160(abi.decode(ret, (uint256))));
+        (ok, ret) = underlying.staticcall(abi.encodeWithSignature("wrapper()"));
+        return ok && ret.length == 32 && abi.decode(ret, (uint256)) == uint256(uint160(account));
+    }
 }
+
+contract IncentivizedWrapper is RewardToken {
+    IncentivizedERC20 public immutable lp;
+    uint256 public totalSupply;
+
+    constructor(address lp_) {
+        lp = IncentivizedERC20(lp_);
+    }
+
+    function mint(address, uint256) public pure override {
+        revert("mint");
+    }
+
+    function wrap(uint256 amount) external {
+        lp.transferFrom(msg.sender, address(this), amount);
+        totalSupply += amount;
+        balanceOf[msg.sender] += amount;
+    }
+
+    function unwrap(uint256 amount) external {
+        require(balanceOf[msg.sender] >= amount, "bal");
+        balanceOf[msg.sender] -= amount;
+        totalSupply -= amount;
+        lp.transfer(msg.sender, amount);
+    }
+
+    function claimRewards(address rewardToken) external {
+        require(balanceOf[msg.sender] > 0 && balanceOf[msg.sender] == totalSupply, "holder");
+        IncentiveLogic(lp.hook()).claim(lp.poolId(), rewardToken, address(this), address(this));
+        RewardToken(rewardToken).transfer(msg.sender, RewardToken(rewardToken).balanceOf(address(this)));
+    }
+}
```

**Why it stops the exploit.** The attack credits the holder with 100e18 of LP liquidity, then has the pool manager `transferFrom` the raw LP. On the patched token that call hits `require(from == wrapper || to == wrapper, "wrap")`. The manager is not the wrapper, so `run()` reverts with `wrap` before `notifyTransfer`. The holder keeps the LP and the liquidity credit, `claim` for the manager never runs, and the caller receives 0 of the 100e18 pot. After the same setup, the holder can still claim the 100e18. Wrapping moves the LP and the liquidity onto the wrapper. A third-party `claim` for the wrapper then reverts with `wrap`, and the wrapper-token holder receives the 100e18 through `claimRewards`. Unwrapping returns the LP.

**Provenance.** Cyfrin's recommended mitigation is a wrapped version of `IncentivizedERC20`, because handling only the Uniswap v4 `PoolManager` is not enough and restricting `claim` to the holder does not stop flash-swap claims. Paladin acknowledged the issue and said it would tell users to wrap the token or to use a receiver that claims and redirects rewards. No protocol fix commit is recorded. The Valkyrie repository is not public. This patch adds that wrapper as a transferable ERC20 on the reduction, keeps the underlying LP on the wrapper, and pays claims to the wrapper-token holder. Underlying transfers must go through the wrapper; without that restriction the same unwrapped recycle still succeeds. The write-up Remediation also lists rejecting `notifyTransfer` from the LP. That check is the PoC control, and it reverts every LP `transferFrom`, so it is not the patch. `IncentiveLogicFixed` is left unchanged. `claimRewards` pays whoever holds the whole wrapper supply when it is called, which keeps this reduction's snapshot reward model (`liq == totalLiquidity`). A production wrapper must checkpoint rewards per holder on wrapper-token transfers rather than pay on an instantaneous balance, because Cyfrin notes that wrapper tokens held in a pool could otherwise be flash-borrowed to claim.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu.sol](patch/src/test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu.sol); [test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu_patch.sol](test/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claims_reward_token` (control, original code) | PASS: caller receives 100e18 of RWD, holder is paid 0, manager holds the liquidity |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `wrap`; after the same setup the recycle still reverts, the holder keeps the liquidity and claims 100e18, the caller and the manager receive 0 |
| `test_patched_holderClaimAndWrapStillWork` (claim, wrap, unwrap) | PASS: wrap moves 100e18 LP and liquidity onto the wrapper; a third-party `claim` for the wrapper reverts with `wrap` and the pot stays 100e18; after the wrapper tokens move, the new holder claims 100e18 and unwrap returns the LP |
| `test_patched_eoaHolderClaims` (EOA holder) | PASS: an EOA credited with 100e18 claims the 100e18 pot directly; after a second 100e18 deposit it wraps, and `claimRewards` pays it the second 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed LP. "Go to the fix" stops on the `wrap` check in `transferFrom`.

## How to reproduce

```bash
cd 61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61562-rewards-can-be-stolen-when-incentivizederc20-tokens-are-recu.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2025-03-12-cyfrin-paladin-valkyrie-v2.0.md
- Vulnerable lines as quoted in that report: `IncentivizedERC20.transferFrom` and the `poolUserLiquidity` move inside the transfer notification.
