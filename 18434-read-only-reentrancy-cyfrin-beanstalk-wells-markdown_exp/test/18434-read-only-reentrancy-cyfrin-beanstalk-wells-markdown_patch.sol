// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Well.getReserves() and
// Well.virtualPrice() revert while the Well's reentrancy lock is held, the fix
// Beanstalk shipped in Basin commit fcbf04a. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18434-read-only-reentrancy-cyfrin-beanstalk-wells-markdown.sol";

// Patch verification for finding 18434 (read-only reentrancy in Well.removeLiquidity).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18434-read-only-reentrancy-cyfrin-beanstalk-wells-markdown_exp.sol.
//
// Run offline: _shared/run_poc.sh 18434-read-only-reentrancy-cyfrin-beanstalk-wells-markdown_exp -vv
contract ReadOnlyReentrancyPatchTest is Test {
    /// Same attack, patched Well: the mid-transfer price read reverts, so the whole
    /// removeLiquidity (and with it the over-borrow) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Well well = exploit.well();
        MockToken loanToken = exploit.loanToken();
        LendingMock lending = exploit.lending();
        assertEq(well.virtualPrice(), 1e18, "setup: fair price");

        vm.expectRevert(bytes("REENTRANCY"));
        exploit.run();

        // Nothing was borrowed: the lender pool keeps all its liquidity.
        assertEq(loanToken.balanceOf(address(lending)), 1000e18, "lender pool intact");
        assertEq(loanToken.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(lending.debt(address(exploit)), 0, "no debt booked");
    }

    /// The Well still works: liquidity can be added and removed and the reserve views
    /// answer normally outside a Well call.
    function test_patched_liquidityAndViewsStillWork() public {
        MockToken t0 = new MockToken();
        MockToken t1 = new MockToken();
        Well well = new Well(IERC20(address(t0)), IERC20(address(t1)));
        t0.mint(address(this), 100e18);
        t1.mint(address(this), 100e18);
        t0.approve(address(well), type(uint256).max);
        t1.approve(address(well), type(uint256).max);

        uint256[] memory amountsIn = new uint256[](2);
        amountsIn[0] = 100e18;
        amountsIn[1] = 100e18;
        assertEq(well.addLiquidity(amountsIn, 0, address(this)), 200e18, "LP minted");
        assertEq(well.virtualPrice(), 1e18, "price after add");

        uint256[] memory minOut = new uint256[](2);
        uint256[] memory out = well.removeLiquidity(100e18, minOut, address(this), type(uint256).max);
        assertEq(out[0], 50e18, "token0 out");
        assertEq(out[1], 50e18, "token1 out");

        uint256[] memory r = well.getReserves();
        assertEq(r[0], 50e18, "reserve0 committed");
        assertEq(r[1], 50e18, "reserve1 committed");
        assertEq(well.virtualPrice(), 1e18, "price after remove");
        assertEq(t0.balanceOf(address(this)), 50e18, "token0 returned");
    }
}
