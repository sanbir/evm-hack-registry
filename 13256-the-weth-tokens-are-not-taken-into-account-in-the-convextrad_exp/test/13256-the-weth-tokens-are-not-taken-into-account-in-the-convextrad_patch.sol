// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ConvexTradeExecutor.totalFunds
// adds weth.balanceOf(address(this)) to the staked LP, idle LP and ETH legs, as the
// ConsenSys Diligence recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad.sol";

// Patch verification for finding 13256 (ConvexTradeExecutor.totalFunds omits WETH).
// The control (the omission happens on the original code) is the PoC's own test,
// test/13256-the-weth-tokens-are-not-taken-into-account-in-the-convextrad_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13256PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched executor: totalFunds reports the full 38e18, so the exploit's
    /// check that it got the short 28e18 fails and nothing is marked as omitted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ConvexTradeExecutor exec = e.exec();
        Weth weth = e.weth();
        Marker marker = e.marker();
        vm.deal(address(this), 10 ether);

        vm.expectRevert(bytes("got"));
        e.run{value: 3 ether}();

        // The run was rolled back: no OMIT marked, the executor kept its 10 WETH.
        assertEq(marker.balanceOf(SINK), 0, "nothing omitted");
        assertEq(weth.balanceOf(address(exec)), 10 ether, "weth still there");
        assertEq(address(exec).balance, 0, "eth returned with the revert");

        // The same state the exploit builds (3 ETH sent in) is now valued in full.
        (bool ok,) = address(exec).call{value: 3 ether}("");
        assertTrue(ok, "fund");
        (uint256 got,) = exec.totalFunds();
        assertEq(got, 38 ether, "staked 20 + idle LP 5 + 3 ETH + 10 WETH");
        assertEq(exec.reported(), 38 ether, "stored");
        console2.log("patched totalFunds");
        console2.log(got);
    }

    /// The patched executor still reports each leg correctly: WETH is added once, and
    /// with no WETH the total is exactly the three legs it reported before.
    function test_patched_totalFundsCountsEveryLeg() public {
        Weth weth = new Weth();
        ConvexTradeExecutor ex = new ConvexTradeExecutor(address(weth), 20 ether, 5 ether);
        vm.deal(address(ex), 3 ether);

        (uint256 noWeth, uint256 atBlock) = ex.totalFunds();
        assertEq(noWeth, 28 ether, "no WETH: staked + idle LP + ETH");
        assertEq(atBlock, block.number, "block");
        assertEq(ex.stakedOut(), 20 ether, "staked leg");
        assertEq(ex.lpOut(), 5 ether, "idle LP leg");
        assertEq(ex.ethOut(), 3 ether, "ETH leg");

        weth.mint(address(ex), 10 ether);
        (uint256 withWeth,) = ex.totalFunds();
        assertEq(withWeth, 38 ether, "WETH counted once");
        assertEq(ex.ethOut(), 3 ether, "ETH leg unchanged");

        // A keeper unwrapping WETH to ETH (modelled as moving the value from the
        // WETH balance to the ETH balance) must not change the reported total.
        Weth weth2 = new Weth();
        ConvexTradeExecutor ex2 = new ConvexTradeExecutor(address(weth2), 20 ether, 5 ether);
        vm.deal(address(ex2), 13 ether);
        (uint256 allEth,) = ex2.totalFunds();
        assertEq(allEth, withWeth, "same value as ETH or as WETH");
    }
}
