// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): HoneyLocker.withdrawLPToken()
// has its two reward-token checks restored, the fix InterPol shipped in interpol-contracts
// commit 81d531b ("H-01: fix"). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit.sol";

// Patch verification for finding 45074 (reward tokens withdrawn through withdrawLPToken
// without the protocol fee). The control (the attack succeeds on the original code) is the
// PoC's own test, test/45074-h-01-reward-tokens-can-be-withdrawn-without-fee-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract RewardFeeBypassPatchTest is Test {
    // HoneyLocker storage: owner (0), honeyQueen (1), beekeeper (2), expirations (3), blocked (4).
    uint256 constant EXPIRATIONS_SLOT = 3;

    function _setExpiration(HoneyLocker locker, address token, uint256 expiration) internal {
        vm.store(address(locker), keccak256(abi.encode(token, EXPIRATIONS_SLOT)), bytes32(expiration));
        assertEq(locker.expirations(token), expiration, "expiration slot");
    }

    /// Same attack, patched locker: withdrawLPToken rejects the reward token, so nothing
    /// leaves without the fee.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token reward = e.reward();
        HoneyLocker locker = e.locker();
        assertTrue(e.queen().isRewardToken(address(reward)), "setup: reward token");
        assertEq(reward.balanceOf(address(locker)), 1000 ether, "setup: locker holds 1000");

        vm.expectRevert(HoneyLocker.HoneyLocker__HasToBeLPToken.selector);
        e.run();

        // The reward balance is still in the locker; the owner took nothing fee-free.
        assertEq(reward.balanceOf(address(locker)), 1000 ether, "locker keeps all 1000");
        assertEq(reward.balanceOf(address(e)), 0, "owner got nothing");
        assertEq(reward.balanceOf(address(e.beekeeper())), 0, "no fee moved either");

        // The same call made directly by the owner (the Exploit) reverts the same way.
        vm.prank(address(e));
        vm.expectRevert(HoneyLocker.HoneyLocker__HasToBeLPToken.selector);
        locker.withdrawLPToken(address(reward), 1000 ether);
    }

    /// Reward tokens still leave through withdrawERC20 and pay the 10% fee.
    function test_patched_rewardWithdrawERC20PaysFee() public {
        Exploit e = new Exploit();
        e.withdrawHonest();
        assertEq(e.reward().balanceOf(address(e)), 900 ether, "owner net");
        assertEq(e.reward().balanceOf(address(e.beekeeper())), 100 ether, "fee");
        assertEq(e.beekeeper().lastFees(), 100 ether, "distributed");
    }

    /// LP tokens still withdraw through withdrawLPToken: an unlocked deposit (expiration 1,
    /// as the protocol's fix records it) right away, a locked one only after expiry.
    function test_patched_lpTokenStillWithdraws() public {
        HoneyQueen queen = new HoneyQueen();
        Beekeeper bee = new Beekeeper();
        HoneyLocker locker = new HoneyLocker(address(this), queen, bee);
        Token unlockedLp = new Token("ULP");
        Token lockedLp = new Token("LLP");
        Token stray = new Token("STRAY");
        unlockedLp.mint(address(locker), 50 ether);
        lockedLp.mint(address(locker), 70 ether);
        stray.mint(address(locker), 5 ether);

        _setExpiration(locker, address(unlockedLp), 1);
        locker.withdrawLPToken(address(unlockedLp), 50 ether);
        assertEq(unlockedLp.balanceOf(address(this)), 50 ether, "unlocked LP withdrawn");

        uint256 expiry = block.timestamp + 30 days;
        _setExpiration(locker, address(lockedLp), expiry);
        vm.expectRevert(HoneyLocker.HoneyLocker__NotExpiredYet.selector);
        locker.withdrawLPToken(address(lockedLp), 70 ether);
        vm.warp(expiry);
        locker.withdrawLPToken(address(lockedLp), 70 ether);
        assertEq(lockedLp.balanceOf(address(this)), 70 ether, "locked LP withdrawn after expiry");
        assertEq(bee.lastFees(), 0, "LP withdrawals take no fee");

        // A token never deposited as LP (expiration 0) must use withdrawERC20.
        vm.expectRevert(HoneyLocker.HoneyLocker__HasToBeLPToken.selector);
        locker.withdrawLPToken(address(stray), 5 ether);
        locker.withdrawERC20(address(stray), 5 ether);
        assertEq(stray.balanceOf(address(this)), 4.5 ether, "stray net of fee");
        assertEq(stray.balanceOf(address(bee)), 0.5 ether, "stray fee");
    }
}
