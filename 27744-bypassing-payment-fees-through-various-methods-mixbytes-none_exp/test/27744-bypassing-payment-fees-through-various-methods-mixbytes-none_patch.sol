// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SwapExecutor27744
// takes its 1% fee on the output balance before dustOut can transfer that
// output away. Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/27744-bypassing-payment-fees-through-various-methods-mixbytes-none.sol";

// Patch verification for finding 27744 (SwapExecutor fees the dust left behind).
// The control (the dust path pays 0 on the original code) is the PoC's own test,
// test/27744-bypassing-payment-fees-through-various-methods-mixbytes-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27744PatchTest is Test {
    address internal constant FEE_TO = 0x9999999999999999999999999999999999999999;

    /// Same run, patched executor: the fee base is the full 1000, so the exploit's
    /// check that it was 2 wei fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("base"));
        e.run();

        assertEq(e.grossParked(), 0, "rolled back");
        assertEq(e.leftForFee(), 0, "no dust base recorded");
        assertEq(e.feePaid(), 0, "no zero fee recorded");
        assertEq(e.attackerGot(), 0, "no payout recorded");
        assertEq(e.feeToGot(), 0, "fee recipient state rolled back");
        assertEq(e.controlFee(), 0, "control rolled back");

        Cash27744 token = new Cash27744();
        SwapExecutor27744 exec = new SwapExecutor27744(token, FEE_TO);
        token.mint(address(exec), 1000 ether);
        uint256 fee = exec.execute(address(this), true);
        assertEq(fee, 10 ether, "dust path fee");
        assertEq(exec.feeBase(), 1000 ether, "base is the output");
        assertEq(exec.feePaid(), 10 ether, "stored");
        assertEq(token.balanceOf(FEE_TO), 10 ether, "fee paid");
        assertEq(token.balanceOf(address(this)), 990 ether, "caller keeps the rest");
        assertEq(token.balanceOf(address(exec)), 0, "executor empty");
        console2.log("patched dust fee");
        console2.log(fee);
        console2.log("patched caller");
        console2.log(token.balanceOf(address(this)));
    }

    /// An honest output pays 1% whether or not the path then skims all but 2 wei.
    /// A later output on the same executor is charged on that output alone.
    function test_patched_fullOutputPaysTheFee() public {
        address user = address(0xBEEF);
        Cash27744 token = new Cash27744();
        SwapExecutor27744 exec = new SwapExecutor27744(token, FEE_TO);

        token.mint(address(exec), 1000 ether);
        uint256 full = exec.execute(user, false);
        assertEq(full, 10 ether, "full fee");
        assertEq(exec.feeBase(), 1000 ether, "full base");
        assertEq(token.balanceOf(FEE_TO), 10 ether, "full recipient");
        assertEq(token.balanceOf(user), 990 ether, "full user");
        assertEq(token.balanceOf(address(exec)), 0, "full empty");

        Cash27744 dustToken = new Cash27744();
        SwapExecutor27744 dust = new SwapExecutor27744(dustToken, FEE_TO);
        dustToken.mint(address(dust), 1000 ether);
        uint256 skimmed = dust.execute(user, true);
        assertEq(skimmed, 10 ether, "skim fee");
        assertEq(dust.feeBase(), 1000 ether, "skim base");
        assertEq(dustToken.balanceOf(FEE_TO), 10 ether, "skim recipient");
        assertEq(dustToken.balanceOf(user), 990 ether, "skim user");
        assertEq(dustToken.balanceOf(address(dust)), 0, "skim empty");

        dustToken.mint(address(dust), 250 ether);
        uint256 second = dust.execute(user, true);
        assertEq(second, 2.5 ether, "second fee");
        assertEq(dust.feeBase(), 250 ether, "second base");
        assertEq(dustToken.balanceOf(FEE_TO), 12.5 ether, "recipient cumulative");
        assertEq(dustToken.balanceOf(user), 1237.5 ether, "user cumulative");
        assertEq(dustToken.balanceOf(address(dust)), 0, "still empty");

        uint256 empty = dust.execute(user, true);
        assertEq(empty, 0, "empty fee");
        assertEq(dust.feePaid(), 0, "empty stored");
        assertEq(dustToken.balanceOf(user), 1237.5 ether, "empty moves nothing");
        console2.log("honest full fee");
        console2.log(full);
        console2.log("honest skim fee");
        console2.log(skimmed);
        console2.log("second fee");
        console2.log(second);
    }
}
