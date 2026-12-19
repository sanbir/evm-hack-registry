// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): afterTokenTransfer
// also calls _setClaimedToMax(from), so claimed[from] tracks the sender's
// remaining GiantLP. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/43034-h-12-sender-transferring-giantmevandfeespool-tokens-can-afte.sol";

// Patch verification for finding 43034 (H-12): transferring GiantLP left
// claimed[from] high, DoS-ing the sender and orphaning later rewards.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43034-h-12-sender-transferring-giantmevandfeespool-tokens-can-afte_exp.sol.
//
// Run offline: forge test --offline -vv
contract GiantLPTransferClaimedPatchTest is Test {
    /// Same attack, patched pool: after the 4 LP transfer claimed[userA] is 1 ETH,
    /// so run()'s require that it stayed 2 ETH reverts and the DoS never lands.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GiantMevAndFeesPool pool = e.pool();
        User userA = e.userA();
        User userB = e.userB();
        uint256 deposit = e.DEPOSIT();
        uint256 reward1 = e.REWARD1();

        vm.deal(address(userA), deposit);
        userA.deposit(pool, deposit);
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), deposit);

        vm.deal(address(pool), address(pool).balance + reward1);
        userA.claim(pool);
        assertEq(userA.ethReceived(), reward1, "userA claimed full 2 ETH reward");
        assertEq(pool.claimed(address(userA), address(pool.lpTokenETH())), reward1);

        vm.expectRevert(bytes("claimed[from] NOT reduced - the bug"));
        e.run();

        // run() rolled back: userA still holds the original 8 LP.
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), deposit, "transfer rolled back");
        assertEq(pool.claimed(address(userA), address(pool.lpTokenETH())), reward1);

        // Replay the same transfer without the exploit's stale-claimed check.
        userA.transferLP(pool.lpTokenETH(), address(userB), 4 ether);
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), 4 ether, "userA left with 4 LP");
        assertEq(pool.lpTokenETH().balanceOf(address(userB)), 4 ether, "userB received 4 LP");
        assertEq(
            pool.claimed(address(userA), address(pool.lpTokenETH())),
            1 ether,
            "claimed[from] scaled to remaining 4 LP"
        );

        assertTrue(userA.tryTransferLP(pool.lpTokenETH(), address(userB), 1 ether), "further transfer works");
        // Restore the 4/4 split so round-2 shares stay equal.
        userB.transferLP(pool.lpTokenETH(), address(userA), 1 ether);
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), 4 ether);
        assertEq(pool.lpTokenETH().balanceOf(address(userB)), 4 ether);

        (bool previewOk, uint256 dueNow) = userA.tryPreview(pool);
        assertTrue(previewOk, "preview no longer reverts");
        assertEq(dueNow, 0, "nothing more owed yet");

        vm.deal(address(pool), address(pool).balance + 2 ether);
        userB.claim(pool);
        assertEq(userB.ethReceived(), 1 ether, "userB claims their half of round 2");

        (bool ok2, uint256 dueA) = userA.tryPreview(pool);
        assertTrue(ok2, "preview still works after round 2");
        assertEq(dueA, 1 ether, "userA is owed their 1 ETH of round 2");
        userA.claim(pool);
        assertEq(userA.ethReceived(), 3 ether, "userA received round 1 (2 ETH) plus round 2 (1 ETH)");
    }

    /// Honest flow: a holder can claim, transfer half their LP, transfer again,
    /// and still collect later rewards proportional to the remaining shares.
    function test_patched_transferThenClaimStillPaysRemainingShare() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        pool.initLP();
        User userA = new User();
        User userB = new User();

        vm.deal(address(userA), 8 ether);
        userA.deposit(pool, 8 ether);

        vm.deal(address(pool), address(pool).balance + 2 ether);
        userA.claim(pool);
        assertEq(userA.ethReceived(), 2 ether, "first claim pays the 2 ETH reward");

        userA.transferLP(pool.lpTokenETH(), address(userB), 4 ether);
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), 4 ether);
        assertEq(pool.claimed(address(userA), address(pool.lpTokenETH())), 1 ether);
        assertEq(pool.claimed(address(userB), address(pool.lpTokenETH())), 1 ether);

        assertTrue(userA.transferLP(pool.lpTokenETH(), address(userB), 1 ether), "second transfer succeeds");
        assertEq(pool.lpTokenETH().balanceOf(address(userA)), 3 ether);
        assertEq(pool.lpTokenETH().balanceOf(address(userB)), 5 ether);

        vm.deal(address(pool), address(pool).balance + 8 ether);
        userA.claim(pool);
        userB.claim(pool);
        // Round 2 is 8 ETH on 8 LP: 3 LP -> 3 ETH, 5 LP -> 5 ETH.
        assertEq(userA.ethReceived(), 5 ether, "userA: 2 ETH round 1 + 3 ETH of round 2");
        assertEq(userB.ethReceived(), 5 ether, "userB: 5 ETH of round 2");
        assertEq(address(pool).balance, 8 ether, "only the 8 ETH deposit remains idle");
    }
}
