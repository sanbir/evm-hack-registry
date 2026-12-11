// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Helper.zapWETH approves
// TokenizedLp for `amount` after pulling the caller's WETH and before calling deposit,
// as the Pashov Audit Group recommendation (C-01) asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/36368-c-01-no-approvals-from-helper-to-tokenizedlp-pashov-audit-gr.sol";

// Patch verification for finding 36368 (UniV3PoolHelper.zapWETH never approves TokenizedLp).
// The control (the zap reverts on the original code) is the PoC's own test,
// test/36368-c-01-no-approvals-from-helper-to-tokenizedlp-pashov-audit-gr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36368PatchTest is Test {
    uint256 internal constant AMOUNT = 100 ether;

    /// Same run, patched helper: the zap no longer reverts, so the run's check that it
    /// did (`require(zapReverted, "zap")`) fails. Then the same helper, called by the same
    /// LockZap role, turns 100 WETH into 100 LP for the caller.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Weth weth = e.weth();
        TokenizedLp lp = e.lp();
        Helper helper = e.helper();

        vm.expectRevert(bytes("zap"));
        e.run();

        // The run was rolled back as a whole: nothing recorded, nothing moved.
        assertFalse(e.zapReverted(), "no reverted zap recorded");
        assertEq(weth.balanceOf(address(e)), 0, "run rolled back");
        assertEq(lp.totalSupply(), 0, "run rolled back: no LP");

        // The zap the run attempts, on the same contracts, now completes.
        weth.mint(address(e), AMOUNT);
        vm.startPrank(address(e));
        weth.approve(address(helper), AMOUNT);
        uint256 liquidity = helper.zapWETH(AMOUNT);
        vm.stopPrank();

        assertEq(liquidity, AMOUNT, "deposit returned 100 LP");
        assertEq(lp.balanceOf(address(e)), AMOUNT, "caller received 100 LP");
        assertEq(weth.balanceOf(address(e)), 0, "caller's 100 WETH was deposited");
        assertEq(weth.balanceOf(address(lp)), AMOUNT, "TokenizedLp holds the 100 WETH");
        assertEq(weth.balanceOf(address(helper)), 0, "nothing stuck in the helper");
        assertEq(helper.allowanceToLp(), 0, "the approval was used up exactly");
        console2.log("patched zap: LP minted to the caller");
        console2.log(lp.balanceOf(address(e)));
    }

    /// The patched helper still behaves as a zap: only LockZap may call it, repeated zaps
    /// each deposit exactly their amount, and no allowance is left behind between calls.
    function test_patched_repeatedZapsDepositExactAmounts() public {
        Weth weth = new Weth();
        TokenizedLp lp = new TokenizedLp(weth);
        Helper helper = new Helper(weth, lp, address(this));

        weth.mint(address(this), 150 ether);
        weth.approve(address(helper), 150 ether);

        assertEq(helper.zapWETH(100 ether), 100 ether, "first zap");
        assertEq(helper.allowanceToLp(), 0, "no leftover allowance after the first zap");
        assertEq(helper.zapWETH(50 ether), 50 ether, "second zap");
        assertEq(helper.allowanceToLp(), 0, "no leftover allowance after the second zap");

        assertEq(lp.balanceOf(address(this)), 150 ether, "150 LP for 150 WETH");
        assertEq(lp.totalSupply(), 150 ether, "total supply");
        assertEq(weth.balanceOf(address(lp)), 150 ether, "TokenizedLp holds 150 WETH");
        assertEq(weth.balanceOf(address(helper)), 0, "helper is empty");

        // The access control is unchanged: anyone but LockZap is still rejected.
        address stranger = address(0xBEEF);
        weth.mint(stranger, 1 ether);
        vm.startPrank(stranger);
        weth.approve(address(helper), 1 ether);
        vm.expectRevert(bytes("lock"));
        helper.zapWETH(1 ether);
        vm.stopPrank();
    }
}
