// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): stakeNxm no longer takes a pool
// address and stakes only into the pool fixed at initialization, the fix EaseDeFi shipped
// (stNXM-Contracts commit 448a741). The Exploit sends the same calldata as before (it reaches
// the old stakeNxm(uint256,address) selector through IStNXMV1).
import "../patch/src/test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm.sol";

/// Stand-in for the protocol's real staking pool at STAKING_POOL: it returns a tokenId on deposit
/// and pays out a small, honest reward on withdraw.
contract HonestPool is IStakingPool {
    uint256 public deposited;

    function depositTo(uint256 amount) external returns (uint256) {
        deposited += amount;
        return 7;
    }

    function withdraw(uint256) external pure returns (uint256) {
        return 3;
    }
}

// Patch verification for AuditVault finding 64082 (stakeNxm accepts a fake staking pool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64082-h-4-owner-can-steal-funds-from-contract-by-calling-stakenxm_exp.sol.
//
// Run offline: forge test --offline -vv
contract StakeNxmPatchTest is Test {
    /// Same attack, patched StNXM: the stakeNxm(amount, fakePool) call hits no function and
    /// reverts, so the fake pool is never recorded and no fake reward is booked.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(exploit.reward(), 0, "no fake reward booked");
        assertFalse(exploit.harmed(), "no harm recorded");
    }

    /// Nobody can point an existing StNXM at a pool of their choosing: the old entry point is
    /// gone, so the balance and the recorded pool stay as initialized.
    function test_patched_cannotRedirectToFakePool() public {
        StNXM staker = new StNXM();
        FakePool fake = new FakePool();

        (bool ok,) = address(staker).call(
            abi.encodeWithSignature("stakeNxm(uint256,address)", uint256(100), address(fake))
        );
        assertFalse(ok, "old stakeNxm(uint256,address) is gone");
        assertEq(staker.pool(), staker.STAKING_POOL(), "pool unchanged");
        assertEq(staker.wrapped(), 1000, "no funds moved");
    }

    /// Honest flow: staking goes to the protocol's pool fixed at initialization, and
    /// getRewards() books only what that pool really pays.
    function test_patched_stakeAndRewardsThroughRealPool() public {
        StNXM staker = new StNXM();
        address realPool = staker.STAKING_POOL();
        vm.etch(realPool, address(new HonestPool()).code);

        staker.stakeNxm(100);
        assertEq(staker.wrapped(), 900, "100 staked");
        assertEq(HonestPool(realPool).deposited(), 100, "deposit reached the real pool");
        assertEq(staker.pool(), realPool, "pool unchanged");

        uint256 r = staker.getRewards();
        assertEq(r, 3, "honest reward");
        assertEq(staker.wrapped(), 903, "only the real reward is booked");
    }
}
