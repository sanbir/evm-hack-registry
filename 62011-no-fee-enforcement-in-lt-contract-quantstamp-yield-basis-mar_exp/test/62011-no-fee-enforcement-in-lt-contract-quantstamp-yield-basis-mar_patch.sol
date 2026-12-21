// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LT stores the Factory
// default min_admin_fee of 10**17 when the deployer passes 0, and _adminFee uses
// that floor. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar.sol";

// Patch verification for finding 62011 (LT.min_admin_fee is never assigned).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62011-no-fee-enforcement-in-lt-contract-quantstamp-yield-basis-mar_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62011PatchTest is Test {
    address internal constant FEE_TO = 0x7777777777777777777777777777777777777777;
    uint256 internal constant GAIN = 1000 ether;

    /// Same run, patched LT: the zero-stake charge takes the 10 percent floor, so
    /// the exploit's check that feePaid is 0 reverts and the gain is not swept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        LT lt = e.lt();

        vm.expectRevert(bytes("no fee"));
        e.run();

        // The run was rolled back: nothing minted, nothing swept, receiver still 0.
        assertEq(token.balanceOf(address(lt)), 0, "lt empty after revert");
        assertEq(token.balanceOf(address(e)), 0, "lp got nothing");
        assertEq(token.balanceOf(FEE_TO), 0, "receiver still 0 after revert");
        assertEq(e.feePaid(), 0, "exploit feePaid unset");
        assertEq(e.lpGot(), 0, "exploit lpGot unset");

        // The same charge the exploit makes now pays the floor.
        token.mint(address(lt), GAIN);
        uint256 fee = lt.charge(GAIN, 0, 1);
        assertEq(fee, 100 ether, "floor fee 100");
        assertEq(lt.feePaid(), 100 ether, "stored fee");
        assertEq(token.balanceOf(FEE_TO), 100 ether, "receiver 100");
        lt.sweep(address(this));
        assertEq(token.balanceOf(address(this)), 900 ether, "lp 900");
        console2.log("patched fee", fee);
        console2.log("patched lp", token.balanceOf(address(this)));
    }

    /// An honest charge still works: a zero constructor argument stores the 10 percent
    /// floor, a 1000 gain at stake ratio 0 pays 100, and a stored nonzero floor is kept.
    function test_patched_zeroStakeChargePaysFloor() public {
        Token token = new Token();
        LT lt = new LT(token, FEE_TO, 0);
        assertEq(lt.minAdminFee(), 0.1 ether, "default floor stored");

        token.mint(address(lt), GAIN);
        uint256 fee = lt.charge(GAIN, 0, 1);
        assertEq(fee, 100 ether, "fee 100");
        assertEq(token.balanceOf(FEE_TO), 100 ether, "receiver 100");
        lt.sweep(address(this));
        assertEq(token.balanceOf(address(this)), 900 ether, "lp 900");

        Token token2 = new Token();
        LT lt2 = new LT(token2, FEE_TO, 0.1 ether);
        assertEq(lt2.minAdminFee(), 0.1 ether, "explicit floor kept");
        token2.mint(address(lt2), GAIN);
        assertEq(lt2.charge(GAIN, 0, 1), 100 ether, "explicit floor fee");
    }
}
