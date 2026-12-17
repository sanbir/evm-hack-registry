// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {ShidoExp2Drain} from "./SHIDO_exp2.sol";

// Patch verification for the SHIDO ShidoLock migration drain (BSC, June 2023).
//
// The fix (patch/fix.diff): lockTokens() reverts with LockPeriodOver() once
// block.timestamp >= lockTimestamp, i.e. once claimTokens() starts paying V2. V1 bought
// on the market after the migration went live can no longer be locked and claimed.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/ShidoLock.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/SHIDO_exp2.sol, ShidoExp2Drain),
// a verbatim copy of the DeFiHackLabs inline attack.
//
// Run offline: _shared/run_poc.sh 2023-06-SHIDO_exp2 --match-path test/SHIDO_exp2_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IShidoLockLike {
    function lockTimestamp() external view returns (uint256);
    function rewardWallet() external view returns (address);
    function userShidoV1(address) external view returns (uint256);
    function userShidoV2(address) external view returns (uint256);
    function lockTokens() external;
    function claimTokens() external;
}

contract ShidoExp2PatchTest is Test {
    IERC20Like constant WBNB = IERC20Like(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    IERC20Like constant SHIDO_V1 = IERC20Like(0x733Af324146DCfe743515D8D77DC25140a07F9e0);
    IERC20Like constant SHIDO_V2 = IERC20Like(0xa963eE460Cf4b474c35ded8fFF91c4eC011FB640);
    IShidoLockLike constant LOCK = IShidoLockLike(0xaF0CA21363219C8f3D8050E7B61Bb5f04e02F8D4);
    address constant REWARD_WALLET = 0x7ef6E527969054afbc0980E00C51D2E645b4A5ef;
    address constant V2_POOL = 0x0fb0dA54b6eF183fB4b67BFe01af44e06D576Ef3;

    string constant PATCHED_RUNTIME = "patch/runtime/0xaf0ca21363219c8f3d8050e7b61bb5f04e02f8d4.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 29_365_171);
        vm.label(address(WBNB), "WBNB");
        vm.label(address(SHIDO_V1), "SHIDOInu (V1)");
        vm.label(address(SHIDO_V2), "SHIDO (V2)");
        vm.label(address(LOCK), "ShidoLock");
        vm.label(REWARD_WALLET, "RewardWallet");
        vm.label(V2_POOL, "SHIDO-V2/WBNB pool");
    }

    function _applyPatch() internal {
        vm.etch(address(LOCK), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original ShidoLock the attack drains the reward wallet and the V2 pool.
    function test_vulnerable_exploitDrainsRewardWallet() public {
        uint256 rewardV2Before = SHIDO_V2.balanceOf(REWARD_WALLET);
        uint256 poolWbnbBefore = WBNB.balanceOf(V2_POOL);

        ShidoExp2Drain drain = new ShidoExp2Drain();
        drain.run();

        uint256 profit = WBNB.balanceOf(address(drain));
        uint256 v2Taken = rewardV2Before - SHIDO_V2.balanceOf(REWARD_WALLET);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: SHIDO V2 pulled from reward wallet", v2Taken, 18);
        emit log_named_decimal_uint("vulnerable: WBNB drained from V2 pool", poolWbnbBefore - WBNB.balanceOf(V2_POOL), 18);
        assertGt(profit, 900 ether, "the vulnerable lock pays out ~977 WBNB");
        assertGt(v2Taken, 1e27, "billions of V2 leave the reward wallet");
    }

    /// The same attack against the patched ShidoLock reverts; nothing leaves the reward wallet.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 rewardV2Before = SHIDO_V2.balanceOf(REWARD_WALLET);
        uint256 poolWbnbBefore = WBNB.balanceOf(V2_POOL);
        uint256 poolV2Before = SHIDO_V2.balanceOf(V2_POOL);
        emit log_named_uint("lockTimestamp", LOCK.lockTimestamp());
        emit log_named_uint("block.timestamp", block.timestamp);

        ShidoExp2Drain drain = new ShidoExp2Drain();
        vm.expectRevert(abi.encodeWithSignature("LockPeriodOver()"));
        drain.run();

        assertEq(WBNB.balanceOf(address(drain)), 0, "attacker gains no WBNB");
        assertEq(SHIDO_V2.balanceOf(address(drain)), 0, "attacker gets no V2");
        assertEq(LOCK.userShidoV1(address(drain)), 0, "no V1 recorded for the attacker");
        assertEq(SHIDO_V2.balanceOf(REWARD_WALLET), rewardV2Before, "reward wallet keeps its V2");
        assertEq(WBNB.balanceOf(V2_POOL), poolWbnbBefore, "V2 pool keeps its WBNB");
        assertEq(SHIDO_V2.balanceOf(V2_POOL), poolV2Before, "V2 pool reserves untouched");
        emit log_named_decimal_uint("patched: reward wallet V2 (unchanged)", SHIDO_V2.balanceOf(REWARD_WALLET), 18);
        emit log_named_decimal_uint("patched: V2 pool WBNB (unchanged)", WBNB.balanceOf(V2_POOL), 18);
    }

    /// The migration still works for a holder who locks before claims open:
    /// lock V1 during the lock period, then claim the same token count of V2 (x 1e9 raw units).
    /// Locking after the deadline reverts for everyone.
    function test_patched_lockBeforeDeadlineThenClaim() public {
        _applyPatch();
        uint256 deadline = LOCK.lockTimestamp();
        address alice = makeAddr("alice");

        // Give alice some V1 from the reward wallet (which holds the V1 migrated so far).
        uint256 seed = 1_000_000 * 1e9; // 1M SHIDOInu
        vm.prank(REWARD_WALLET);
        SHIDO_V1.transfer(alice, seed);
        uint256 v1 = SHIDO_V1.balanceOf(alice);
        assertGt(v1, 0, "alice holds V1");

        // During the lock period: lock all V1.
        vm.warp(deadline - 1 days);
        vm.startPrank(alice);
        SHIDO_V1.approve(address(LOCK), type(uint256).max);
        LOCK.lockTokens();
        vm.stopPrank();
        assertEq(LOCK.userShidoV1(alice), v1, "locked V1 recorded");
        assertEq(SHIDO_V1.balanceOf(alice), 0, "V1 moved to the reward wallet");

        // Claims are not open yet.
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSignature("WaitNotOver()"));
        LOCK.claimTokens();

        // From the deadline on, alice claims; nobody can lock any more.
        vm.warp(deadline);
        uint256 rewardV2Before = SHIDO_V2.balanceOf(REWARD_WALLET);
        vm.prank(alice);
        LOCK.claimTokens();
        assertEq(SHIDO_V2.balanceOf(alice), v1 * 1e9, "1 V1 token -> 1 V2 token");
        assertEq(LOCK.userShidoV1(alice), 0, "lock consumed");
        assertEq(LOCK.userShidoV2(alice), v1 * 1e9, "claim recorded");
        assertEq(rewardV2Before - SHIDO_V2.balanceOf(REWARD_WALLET), v1 * 1e9, "paid from the reward wallet");
        emit log_named_decimal_uint("patched: alice locked V1", v1, 9);
        emit log_named_decimal_uint("patched: alice claimed V2", SHIDO_V2.balanceOf(alice), 18);

        address bob = makeAddr("bob");
        vm.prank(REWARD_WALLET);
        SHIDO_V1.transfer(bob, seed);
        vm.startPrank(bob);
        SHIDO_V1.approve(address(LOCK), type(uint256).max);
        vm.expectRevert(abi.encodeWithSignature("LockPeriodOver()"));
        LOCK.lockTokens();
        vm.stopPrank();
    }
}
