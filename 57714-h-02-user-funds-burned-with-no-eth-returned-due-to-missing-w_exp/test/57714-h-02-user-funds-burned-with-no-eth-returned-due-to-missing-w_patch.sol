// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StPlumeMinter._unstake no
// longer returns early on the explicit-validator path, so execution falls through to
// the withdrawalRequests[msg.sender] write, as in Mystic's remediation commit bde77bc.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// run it performs.
import "../patch/src/test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w.sol";

// Patch verification for finding 57714 (validator unstake burns frxETH and never
// records the withdrawal). The control (the loss happens on the original code) is the
// PoC's own test, test/57714-h-02-user-funds-burned-with-no-eth-returned-due-to-missing-w_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57714PatchTest is Test {
    /// Same run, patched minter: the validator unstake records a 10 WETH request, so the
    /// run's check that the request is missing (require(requestAmount == 0)) reverts and
    /// the whole run is rolled back. Nothing is burned and nothing is stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset frx = e.frxETH();
        Asset weth = e.weth();
        Validator plume = e.plume();
        StPlumeMinter minter = e.minter();

        vm.expectRevert(bytes("request missing"));
        e.run();

        // The run was rolled back: the staker keeps its 10 frxETH, the minter holds no
        // stranded WETH and no zero-paying request was left behind.
        assertEq(frx.balanceOf(address(e)), 10 ether, "staker keeps 10 frxETH");
        assertEq(weth.balanceOf(address(minter)), 0, "no WETH stuck in the minter");
        assertEq(weth.balanceOf(address(plume)), 10 ether, "validator still holds 10 WETH");
        assertEq(minter.requestOf(address(e)), 0, "no request left behind");
    }

    /// The same validator unstake by an honest staker now records the request, and
    /// withdraw pays the full 10 WETH: frxETH burned, WETH received, minter empty.
    function test_patched_validatorUnstakeIsPaidOut() public {
        Asset frx = new Asset("frxETH", "frxETH");
        Asset weth = new Asset("WETH", "WETH");
        Validator plume = new Validator(weth);
        StPlumeMinter minter = new StPlumeMinter(frx, weth, plume);
        frx.mint(address(this), 10 ether);
        weth.mint(address(plume), 10 ether);

        uint256 unstaked = minter.unstakeFromValidator(10 ether, 1);
        assertEq(unstaked, 10 ether, "returns the unstaked amount");
        assertEq(frx.balanceOf(address(this)), 0, "10 frxETH burned");
        assertEq(minter.requestOf(address(this)), 10 ether, "request recorded");
        (, uint256 ts) = minter.withdrawalRequests(address(this));
        assertEq(ts, block.timestamp, "request timestamp");
        assertEq(weth.balanceOf(address(minter)), 10 ether, "WETH released into the minter");

        uint256 paid = minter.withdraw(address(this));
        assertEq(paid, 10 ether, "withdraw pays 10 WETH");
        assertEq(weth.balanceOf(address(this)), 10 ether, "staker received 10 WETH");
        assertEq(weth.balanceOf(address(minter)), 0, "minter empty");
        assertEq(minter.requestOf(address(this)), 0, "request cleared");
        console2.log("patched withdraw paid (wei)");
        console2.log(paid);
    }

    /// The unchanged guards still hold: a second unstake while a request is pending
    /// reverts, and the explicit-validator path cannot be used to double-book.
    function test_patched_pendingRequestBlocksSecondUnstake() public {
        Asset frx = new Asset("frxETH", "frxETH");
        Asset weth = new Asset("WETH", "WETH");
        Validator plume = new Validator(weth);
        StPlumeMinter minter = new StPlumeMinter(frx, weth, plume);
        frx.mint(address(this), 20 ether);
        weth.mint(address(plume), 20 ether);

        minter.unstakeFromValidator(10 ether, 1);
        vm.expectRevert(bytes("Withdrawal already requested"));
        minter.unstakeFromValidator(10 ether, 1);

        assertEq(minter.withdraw(address(this)), 10 ether, "first request paid");
        // After withdrawing, the staker can unstake the rest.
        minter.unstakeFromValidator(10 ether, 1);
        assertEq(minter.withdraw(address(this)), 10 ether, "second request paid");
        assertEq(weth.balanceOf(address(this)), 20 ether, "all 20 WETH received");
        assertEq(frx.balanceOf(address(this)), 0, "all frxETH burned");
    }
}
