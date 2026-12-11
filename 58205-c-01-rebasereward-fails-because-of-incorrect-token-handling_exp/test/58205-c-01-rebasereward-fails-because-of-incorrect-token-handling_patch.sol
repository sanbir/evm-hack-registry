// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RebaseReward.incentivize()
// only accepts KITTEN, the token getReward() pays out through veKitten.deposit_for.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol";

// Patch verification for finding 58205 (KittenSwap C-01, RebaseReward pays any reward as KITTEN).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58205-c-01-rebasereward-fails-because-of-incorrect-token-handling_exp.sol.
//
// Run offline: forge test --offline -vv
contract RebaseRewardPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant AMT = 100e18;
    uint256 internal constant TOKEN_ID = 1;

    /// Same attack, patched RebaseReward: the token0 incentive is rejected, so no KITTEN
    /// is deposited for it and no token0 gets stuck.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MiniToken token0 = exploit.token0();
        MiniToken kitten = exploit.kitten();
        VotingEscrow ve = exploit.ve();
        RebaseReward rr = exploit.vuln();

        // RebaseReward already holds 100 KITTEN owed to real KITTEN reward claimers.
        kitten.mint(address(rr), AMT);

        vm.expectRevert(bytes("RebaseReward: only KITTEN"));
        exploit.run();

        assertEq(kitten.balanceOf(address(rr)), AMT, "KITTEN stash intact");
        assertEq(ve.lockedKitten(TOKEN_ID), 0, "no KITTEN deposited for a token0 reward");
        assertEq(kitten.balanceOf(address(ve)), 0, "escrow received no KITTEN");
        assertEq(token0.balanceOf(address(rr)), 0, "no token0 locked in RebaseReward");
        assertEq(rr.rewardOf(address(token0)), 0, "no token0 reward booked");
        assertEq(token0.balanceOf(SINK), 0, "harm probe empty");
    }

    /// Honest flow: a KITTEN incentive is accepted and claimed into the escrow for the tokenId.
    function test_patched_kittenRewardStillDepositedForTokenId() public {
        MiniToken kitten = new MiniToken("Kitten", "KITTEN");
        VotingEscrow ve = new VotingEscrow(IERC20(address(kitten)));
        RebaseReward rr = new RebaseReward(ve, IERC20(address(kitten)));

        kitten.mint(address(this), 50e18);
        kitten.approve(address(rr), type(uint256).max);
        rr.incentivize(address(kitten), 50e18);
        assertEq(rr.rewardOf(address(kitten)), 50e18, "KITTEN reward booked");
        assertEq(kitten.balanceOf(address(rr)), 50e18, "KITTEN pulled in");

        rr.getReward(7, address(kitten), 1, address(this));
        assertEq(ve.lockedKitten(7), 50e18, "tokenId credited 50 KITTEN");
        assertEq(kitten.balanceOf(address(ve)), 50e18, "escrow holds the KITTEN");
        assertEq(kitten.balanceOf(address(rr)), 0, "RebaseReward paid out exactly the reward");
        assertEq(rr.rewardOf(address(kitten)), 0, "reward cleared");
    }

    /// A non-KITTEN incentive is refused up front; the sender keeps the tokens.
    function test_patched_nonKittenIncentiveRejected() public {
        MiniToken token0 = new MiniToken("Token0", "TK0");
        MiniToken kitten = new MiniToken("Kitten", "KITTEN");
        VotingEscrow ve = new VotingEscrow(IERC20(address(kitten)));
        RebaseReward rr = new RebaseReward(ve, IERC20(address(kitten)));

        token0.mint(address(this), 10e18);
        token0.approve(address(rr), type(uint256).max);
        vm.expectRevert(bytes("RebaseReward: only KITTEN"));
        rr.incentivize(address(token0), 10e18);
        assertEq(token0.balanceOf(address(this)), 10e18, "sender keeps token0");
        assertEq(token0.balanceOf(address(rr)), 0, "nothing stuck in RebaseReward");
    }
}
