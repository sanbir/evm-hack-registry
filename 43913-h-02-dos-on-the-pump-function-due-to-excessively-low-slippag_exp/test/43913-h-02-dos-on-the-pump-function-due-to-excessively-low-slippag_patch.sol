// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UltiPump.MAX_SWAP_SLIPPAGE_BPS
// is 132, the value the deployed ULTI token uses after Pashov H-02. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43913-h-02-dos-on-the-pump-function-due-to-excessively-low-slippag.sol";

// Patch verification for finding 43913 (99 bps of pump slippage cannot cover a 1% pool fee).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43913-h-02-dos-on-the-pump-function-due-to-excessively-low-slippag_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43913PatchTest is Test {
    /// Same attack, patched pump: the 132 bps floor is 986.8, the 1% fee fill of 990
    /// clears it, and run() then reverts on its own check that the cap is still 99.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UltiPump pump = e.pump();
        MiniToken inputToken = e.inputToken();
        MiniToken ulti = e.ulti();

        assertEq(pump.MAX_SWAP_SLIPPAGE_BPS(), 132, "setup: shipped cap");
        assertEq(inputToken.balanceOf(address(pump)), 1000 ether, "setup: pump holds 1000 input");
        assertEq(ulti.balanceOf(address(pump)), 0, "setup: no ULTI yet");

        vm.expectRevert(bytes("bps"));
        e.run();

        // run() rolled back, so the inventory is still there. The DoS itself is gone:
        // the same pump now accepts the 1 percent fee fill.
        pump.approveRouter();
        uint256 minInternal = 1000 ether * (10000 - 132) / 10000;
        uint256 out = pump.pump(1000 ether, 1);

        emit log_named_decimal_uint("patched: minInternal", minInternal, 18);
        emit log_named_decimal_uint("patched: ulti out", out, 18);
        emit log_named_decimal_uint("patched: input left", inputToken.balanceOf(address(pump)), 18);
        emit log_named_decimal_uint("patched: ulti bought", ulti.balanceOf(address(pump)), 18);

        assertEq(minInternal, 986.8 ether, "132 bps floor");
        assertEq(out, 990 ether, "received after 1% fee");
        assertEq(ulti.balanceOf(address(pump)), 990 ether, "pump holds the ULTI");
        assertEq(inputToken.balanceOf(address(pump)), 0, "input spent");
        assertEq(pump.lastMinInternal(), 986.8 ether, "recorded floor");
    }

    /// An honest pump still works, and a caller minimum above the fill still reverts.
    function test_patched_pumpAcceptsOnePercentFee() public {
        MiniToken inputToken = new MiniToken("WETH");
        MiniToken ulti = new MiniToken("ULTI");
        MockSwap router = new MockSwap();
        UltiPump pump = new UltiPump(inputToken, ulti, router);
        inputToken.mint(address(pump), 1000 ether);
        pump.approveRouter();

        uint256 out = pump.pump(1000 ether, 1);
        assertEq(pump.MAX_SWAP_SLIPPAGE_BPS(), 132, "cap");
        assertEq(pump.lastMinInternal(), 986.8 ether, "floor");
        assertEq(out, 990 ether, "fill");
        assertEq(ulti.balanceOf(address(pump)), 990 ether, "ulti balance");
        assertEq(inputToken.balanceOf(address(pump)), 0, "input spent");

        MiniToken input2 = new MiniToken("WETH");
        MiniToken ulti2 = new MiniToken("ULTI");
        MockSwap router2 = new MockSwap();
        UltiPump pump2 = new UltiPump(input2, ulti2, router2);
        input2.mint(address(pump2), 1000 ether);
        pump2.approveRouter();
        vm.expectRevert(bytes("slippage"));
        pump2.pump(1000 ether, 991 ether);
        assertEq(input2.balanceOf(address(pump2)), 1000 ether, "high min leaves input");
        assertEq(ulti2.balanceOf(address(pump2)), 0, "high min buys nothing");
    }
}
