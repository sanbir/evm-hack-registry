// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.initiateRollover()
// requires priorLoan == activeLoan before calculateRollover() reads its numbers, the
// check OtterSec recommended. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, Pool, Cash, HonestLoan, FakeLoan} from
    "../patch/src/test/47890-loan-address-validation-ottersec-none-opentrade-pdf.sol";

// Patch verification for finding 47890 (OpenTrade initiateRollover trusts an arbitrary priorLoan).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/47890-loan-address-validation-ottersec-none-opentrade-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47890PatchTest is Test {
    /// Same attack, patched Pool: the fake prior loan is rejected before its principal()
    /// is read, so nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Cash token = e.token();
        assertEq(token.balanceOf(address(pool)), 1000 ether, "setup: pool funded");
        assertEq(pool.activeLoan(), address(e.honest()), "setup: honest loan is active");

        vm.expectRevert(bytes("Pool: invalid loan"));
        e.run();

        // The lenders' cash stays in the pool; the controller's loan gets nothing.
        assertEq(token.balanceOf(address(pool)), 1000 ether, "pool intact");
        assertEq(token.balanceOf(e.ADMIN_LOAN()), 0, "controller's loan got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(pool.assetsMoved(), 0, "no rollover booked");
    }

    /// The controller can also not call initiateRollover directly with a fake loan.
    function test_patched_directFakeRolloverReverts() public {
        Cash token = new Cash();
        HonestLoan honest = new HonestLoan();
        Pool pool = new Pool(token, address(this), address(honest));
        FakeLoan fake = new FakeLoan(token, address(pool));
        token.mint(address(pool), 1000 ether);

        vm.expectRevert(bytes("Pool: invalid loan"));
        pool.initiateRollover(address(uint160(0xA0)), address(fake));
        assertEq(token.balanceOf(address(pool)), 1000 ether, "pool intact");
    }

    /// An honest rollover of the active loan still works and moves exactly principal + interest.
    function test_patched_activeLoanRolloverStillWorks() public {
        Cash token = new Cash();
        HonestLoan honest = new HonestLoan();
        Pool pool = new Pool(token, address(this), address(honest));
        token.mint(address(pool), 1000 ether);
        address nextLoan = address(uint160(0xA1));

        pool.initiateRollover(nextLoan, pool.activeLoan());

        assertEq(pool.assetsMoved(), 110 ether, "booked");
        assertEq(token.balanceOf(nextLoan), 110 ether, "moved");
        assertEq(token.balanceOf(address(pool)), 890 ether, "left");
    }
}
