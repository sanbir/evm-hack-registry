// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MultiFeeDistribution.exit
// reduces total by unlocked + earned and sets both to 0, the fix Radiant shipped
// (OpenZeppelin audit, PR #66, commit 1830760). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m.sol";

// Patch verification for finding 32846 (exit leaves unlocked and earned set).
// The control (the 50 RDNT lock freezes on the original code) is the PoC's own test,
// test/32846-incorrect-accounting-of-earned-and-unlocked-tokens-on-exit-m_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding32846PatchTest is Test {
    /// Same run, patched exit: withdrawLock no longer underflows, so the exploit's
    /// check that the lock stayed frozen fails and the run reverts with "lock moved".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Rdnt token = e.token();
        MultiFeeDistribution mfd = e.mfd();

        vm.expectRevert(bytes("lock moved"));
        e.run();

        // The same two calls, made directly by the staker, now return all 150 RDNT.
        vm.startPrank(address(e));
        mfd.exit(false);
        assertEq(token.balanceOf(address(e)), 100 ether, "exit pays 40 unlocked + 60 earned");
        (uint256 total, uint256 unlocked, uint256 earned, uint256 locked) = mfd.balances(address(e));
        assertEq(total, 50 ether, "total is the lock");
        assertEq(unlocked, 0, "unlocked reset");
        assertEq(earned, 0, "earned reset");
        assertEq(locked, 50 ether, "lock untouched");

        mfd.withdrawLock();
        vm.stopPrank();
        assertEq(token.balanceOf(address(e)), 150 ether, "staker has all 150 RDNT");
        assertEq(token.balanceOf(address(mfd)), 0, "nothing frozen");
        (total,,, locked) = mfd.balances(address(e));
        assertEq(total, 0, "position empty");
        assertEq(locked, 0, "lock paid");
        console2.log("patched: staker balance after exit + withdrawLock");
        console2.log(token.balanceOf(address(e)));
    }

    /// Exit still applies the vesting penalty: with the 60 earned still vesting, this
    /// model charges all of it as penalty + burn, so the staker gets the 40 unlocked,
    /// unlocked and earned are reset, total keeps only the lock, and the lock withdraws.
    /// A second read of withdrawableBalance finds nothing left to withdraw.
    function test_patched_exitWithVestingPenalty() public {
        Rdnt token = new Rdnt();
        MultiFeeDistribution mfd = new MultiFeeDistribution(token);
        address user = address(0xBEEF);
        mfd.seed(user, 40 ether, 60 ether, 50 ether);
        // seed() writes the earned entry with unlockTime 0 (vested). Move it into the
        // future: userEarnings is slot 2 (stakingToken 0, balances 1), and entry 0 of the
        // user's array is {amount, unlockTime} at keccak(keccak(user, 2)).
        bytes32 arraySlot = keccak256(abi.encode(user, uint256(2)));
        uint256 first = uint256(keccak256(abi.encode(arraySlot)));
        vm.store(address(mfd), bytes32(first + 1), bytes32(block.timestamp + 1 days));
        (uint256 amount, uint256 penalty, uint256 burn) = mfd.withdrawableBalance(user);
        assertEq(amount, 40 ether, "40 unlocked; the 60 vesting is all penalty + burn");
        assertEq(penalty + burn, 60 ether, "the vesting earnings");

        vm.prank(user);
        mfd.exit(false);
        assertEq(token.balanceOf(user), 40 ether, "paid the 40 unlocked");
        (uint256 total, uint256 unlocked, uint256 earned, uint256 locked) = mfd.balances(user);
        assertEq(total, 50 ether, "total is the lock");
        assertEq(unlocked + earned, 0, "both reset");
        assertEq(locked, 50 ether, "lock untouched");
        (amount, penalty, burn) = mfd.withdrawableBalance(user);
        assertEq(amount + penalty + burn, 0, "nothing withdrawable twice");

        vm.prank(user);
        mfd.withdrawLock();
        assertEq(token.balanceOf(user), 90 ether, "lock paid: 40 + 50");
    }
}
