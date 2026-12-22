// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {
    Exploit,
    BvtRewardVault,
    MiniToken
} from "../patch/src/test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use.sol";

// Patch test for finding 62638 [C-01]. The patched BvtRewardVault.withdraw() skips the
// staker's own entry in the delegation loop and uses floor division, so the per-delegatee
// shares never sum past `amount` and `remainingAmount` cannot underflow.
// The control (the attack works on the original code) is the PoC's own test:
// test/62638-c-01-withdrawal-calculation-causes-underflow-locking-all-use_exp.sol.
contract BvtWithdrawUnderflowPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER_A = address(0xAAAA);
    address internal constant USER_B = address(0xBBBB);

    uint256 internal constant STAKE = 3 ether;
    uint256 internal constant WITHDRAW_AMT = 2 ether;

    MiniToken internal bvt;
    BvtRewardVault internal vault;

    /// Same position as the PoC: a 3-BVT stake split 1/1/1 between the staker itself,
    /// USER_A and USER_B.
    function _seedPatchedVault() internal {
        bvt = new MiniToken("BeraBTC Vault Token", "BVT");
        vault = new BvtRewardVault(address(bvt));

        address[] memory dUsers = new address[](3);
        dUsers[0] = address(this);
        dUsers[1] = USER_A;
        dUsers[2] = USER_B;
        uint256[] memory dAmounts = new uint256[](3);
        dAmounts[0] = 1 ether;
        dAmounts[1] = 1 ether;
        dAmounts[2] = 1 ether;

        bvt.mint(address(vault), STAKE);
        vault.seed(address(this), STAKE, dUsers, dAmounts);
    }

    /// The same Exploit.run() against the patched vault. The 2-BVT withdraw no longer
    /// reverts, so the PoC's own `require(buggyReverted, ...)` fails and the whole run
    /// reverts: no LOCKED-BVT marker is minted to the SINK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("buggy withdraw must revert (underflow)"));
        e.run();

        assertFalse(e.buggyReverted(), "patched run recorded no revert");
        assertEq(e.markerAddr(), address(0), "no marker deployed");
        assertEq(e.sinkMarkerBalance(), 0, "nothing recorded as locked");

        // The same legitimate withdraw, called directly: it succeeds and releases 2 BVT.
        _seedPatchedVault();
        vault.withdraw(WITHDRAW_AMT);
        assertEq(bvt.balanceOf(address(vault)), STAKE - WITHDRAW_AMT, "patched vault released 2 BVT");
        console.log("vault BVT after 2-BVT withdraw:", bvt.balanceOf(address(vault)));
    }

    /// Honest partial withdraw: each delegatee's share is floored and paid once, the
    /// staker receives the remainder, and the parts add up to exactly `amount`.
    function test_patched_partialWithdrawSplitsExactly() public {
        _seedPatchedVault();
        vault.withdraw(WITHDRAW_AMT);

        uint256 share = (1 ether * WITHDRAW_AMT) / STAKE; // 666666666666666666
        assertEq(bvt.balanceOf(USER_A), share, "USER_A floor share");
        assertEq(bvt.balanceOf(USER_B), share, "USER_B floor share");
        assertEq(bvt.balanceOf(address(this)), WITHDRAW_AMT - 2 * share, "staker gets the remainder");
        assertEq(
            bvt.balanceOf(USER_A) + bvt.balanceOf(USER_B) + bvt.balanceOf(address(this)),
            WITHDRAW_AMT,
            "paid out exactly amount"
        );
        console.log("USER_A:", bvt.balanceOf(USER_A));
        console.log("USER_B:", bvt.balanceOf(USER_B));
        console.log("staker:", bvt.balanceOf(address(this)));
    }

    /// Honest full withdraw of the whole 3-BVT position empties the vault.
    function test_patched_fullWithdrawReleasesWholeStake() public {
        _seedPatchedVault();
        vault.withdraw(STAKE);

        assertEq(bvt.balanceOf(address(vault)), 0, "vault emptied");
        assertEq(bvt.balanceOf(USER_A), 1 ether, "USER_A gets its 1 BVT");
        assertEq(bvt.balanceOf(USER_B), 1 ether, "USER_B gets its 1 BVT");
        assertEq(bvt.balanceOf(address(this)), 1 ether, "staker gets its own 1 BVT once");
    }
}
