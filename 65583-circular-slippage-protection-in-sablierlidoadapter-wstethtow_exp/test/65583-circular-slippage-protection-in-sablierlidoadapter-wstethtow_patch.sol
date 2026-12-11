// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SablierLidoAdapter._wstETHToWeth
// derives minEthOut from a Chainlink stETH/ETH feed instead of Curve's get_dy, and reverts on a
// zero oracle price, the fix Sablier shipped in commits 2e0abaf and 7fae842. The Exploit's
// constructor also wires the feed (deployed after Bob, so CREATE 1-6 keep their addresses);
// run() is unchanged.
import "../patch/src/test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow.sol";

// Patch verification for finding 65583 (circular slippage protection in _wstETHToWeth).
// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/65583-circular-slippage-protection-in-sablierlidoadapter-wstethtow_exp.sol.
//
// Run offline: forge test --offline -vv
contract Sablier65583PatchTest is Test {
    function setUp() public {
        vm.warp(0x65b0a380);
    }

    /// Same attack, patched adapter: minEthOut is 99.5 WETH from the oracle, the skewed pool pays
    /// only 96, so Curve's own min_dy check reverts the swap and the whole unstake rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        SablierLidoAdapter adapter = exploit.adapter();
        SablierBob bob = exploit.bob();
        MockWETH weth = exploit.weth();

        vm.expectRevert(bytes("slippage"));
        exploit.run();

        // Nothing was unstaked at the depressed rate: the vault keeps its 100 wstETH and can
        // still be unstaked later at a fair price.
        assertEq(adapter.getWethReceivedAfterUnstaking(1), 0, "no depressed WETH amount recorded");
        assertEq(adapter.getTotalYieldBearingTokenBalance(1), 100 ether, "vault keeps its wstETH");
        assertEq(exploit.wsteth().balanceOf(address(adapter)), 100 ether, "adapter still holds the wstETH");
        assertTrue(bob.isStakedInAdapter(), "vault still staked");
        assertEq(weth.balanceOf(address(bob)), 0, "Bob received nothing at the skewed rate");
        assertEq(weth.balanceOf(address(exploit)), 0, "no sandwich profit");
        assertEq(exploit.curve().poolManipulationBps(), 0, "front-run rolled back with the revert");

        // The vault then unstakes at the fair rate: users get the full 100 WETH.
        bob.unstakeTokensViaAdapter();
        assertEq(adapter.getWethReceivedAfterUnstaking(1), 100 ether, "fair unstake afterwards");
        assertEq(weth.balanceOf(address(bob)), 100 ether);
    }

    /// Honest flow: with an unskewed pool the unstake pays 1:1 (minEthOut 99.5 from the oracle).
    function test_patched_unstakeAtFairPricePaysFull() public {
        Exploit exploit = new Exploit();
        SablierLidoAdapter adapter = exploit.adapter();
        SablierBob bob = exploit.bob();

        uint128 received = bob.unstakeTokensViaAdapter();

        assertEq(received, 100 ether);
        assertEq(adapter.getWethReceivedAfterUnstaking(1), 100 ether);
        assertEq(exploit.weth().balanceOf(address(bob)), 100 ether);
        assertEq(exploit.weth().balanceOf(address(exploit)), 0, "no sandwich profit");
        assertFalse(bob.isStakedInAdapter());
    }

    /// Users can still exit through normal market slippage: a 0.3% pool move stays within the
    /// 0.5% tolerance measured against the oracle price.
    function test_patched_smallPoolMoveWithinToleranceStillUnstakes() public {
        Exploit exploit = new Exploit();
        exploit.curve().setPoolManipulation(30); // 0.3%

        uint128 received = exploit.bob().unstakeTokensViaAdapter();

        assertEq(received, 99.7 ether);
        assertEq(exploit.adapter().getWethReceivedAfterUnstaking(1), 99.7 ether);
    }

    /// The 7fae842 check: a zero oracle price would mean minEthOut = 0 (an unlimited-slippage
    /// swap), so the unstake reverts instead.
    function test_patched_zeroOraclePriceReverts() public {
        MockWETH steth = new MockWETH();
        MockWETH weth = new MockWETH();
        MockCurvePool curve = new MockCurvePool(steth, weth);
        MockWstETH wsteth = new MockWstETH(steth);
        SablierLidoAdapter adapter = new SablierLidoAdapter(wsteth, weth, steth, curve);
        SablierBob bob = new SablierBob(adapter);
        adapter.setSablierBob(address(bob));
        adapter.setStETHETHOracle(address(new MockStETHETHFeed(0)));
        adapter.seedVault(1, 100 ether);

        vm.expectRevert(bytes("oracle price zero"));
        bob.unstakeTokensViaAdapter();
        assertEq(adapter.getTotalYieldBearingTokenBalance(1), 100 ether);
    }
}
