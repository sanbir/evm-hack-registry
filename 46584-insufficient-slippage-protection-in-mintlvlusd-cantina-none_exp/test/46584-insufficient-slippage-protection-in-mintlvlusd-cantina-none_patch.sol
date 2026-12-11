// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LevelBaseReserveManager.mintlvlUSD
// subtracts the 5 bps slippage slice from the quote (`-=`) instead of assigning it (`=`),
// the change Level shipped in Level-Money/contracts PR 25. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/46584-insufficient-slippage-protection-in-mintlvlusd-cantina-none.sol";

// Patch verification for finding 46584 (mintlvlUSD overwrites the slippage minimum).
// The control (the 0.5 fill clears the 0.5 floor on the original code) is the PoC's own test,
// test/46584-insufficient-slippage-protection-in-mintlvlusd-cantina-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46584PatchTest is Test {
    /// Same run, patched manager: minOut is 999.5, the 0.5 fill fails it, the whole run is
    /// rolled back and the minter keeps the 1,000 collateral.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("minOut"));
        e.run();

        // Rolled back: no manager deployed, nothing received.
        assertEq(address(e.manager()), address(0), "run rolled back");
        assertEq(e.received(), 0, "no dust fill received");

        // The same flow step by step against the patched manager: the dust fill is refused
        // and the collateral stays with the minter.
        MockToken collateral = new MockToken("USD Coin", "USDC");
        MockToken lvl = new MockToken("Level USD", "lvlUSD");
        LevelMinting minting = new LevelMinting(lvl);
        LevelBaseReserveManager manager = new LevelBaseReserveManager(minting);
        collateral.mint(address(this), 1000 ether);
        collateral.approve(address(manager), 1000 ether);

        vm.expectRevert(bytes("minOut"));
        manager.mintlvlUSD(address(collateral), 1000 ether);

        assertEq(collateral.balanceOf(address(this)), 1000 ether, "collateral not taken");
        assertEq(collateral.balanceOf(address(minting)), 0, "minting contract got nothing");
        assertEq(lvl.balanceOf(address(this)), 0, "no dust lvlUSD minted");
        assertEq(manager.minOutPassed(), 0, "no order submitted");
    }

    /// Honest mints still work, and the floor is exactly the quote minus 5 bps:
    /// a fill within 5 bps of the quote clears it, a fill just beyond 5 bps does not.
    function test_patched_mintEnforcesQuoteMinusSlippage() public {
        MockToken collateral = new MockToken("USD Coin", "USDC");
        MockToken lvl = new MockToken("Level USD", "lvlUSD");
        LevelMinting minting = new LevelMinting(lvl); // always fills 0.5 lvlUSD
        LevelBaseReserveManager manager = new LevelBaseReserveManager(minting);
        collateral.mint(address(this), 10 ether);
        collateral.approve(address(manager), type(uint256).max);

        // 1:1 fill: 0.5 collateral in, 0.5 lvlUSD out. minOut = 0.5 - 0.5 * 5 / 10_000.
        uint256 out = manager.mintlvlUSD(address(collateral), 0.5 ether);
        assertEq(out, 0.5 ether, "fair fill");
        assertEq(manager.minOutPassed(), 0.5 ether - 0.00025 ether, "minOut = quote minus 5 bps");
        console2.log("minOut for a 0.5 quote", manager.minOutPassed());
        assertEq(lvl.balanceOf(address(this)), 0.5 ether, "lvlUSD minted");
        assertEq(collateral.balanceOf(address(minting)), 0.5 ether, "collateral moved");

        // 0.50025 quote: minOut = 0.50025 - 0.000250125 = 0.499999875, the 0.5 fill is within 5 bps.
        out = manager.mintlvlUSD(address(collateral), 0.50025 ether);
        assertEq(out, 0.5 ether, "fill within slippage accepted");
        assertEq(manager.minOutPassed(), 0.499999875 ether, "floor just below the fill");
        assertEq(lvl.balanceOf(address(this)), 1 ether, "second mint credited");

        // 0.5003 quote: minOut = 0.5003 - 0.00025015 = 0.50004985 > 0.5, more than 5 bps short.
        vm.expectRevert(bytes("minOut"));
        manager.mintlvlUSD(address(collateral), 0.5003 ether);
        assertEq(lvl.balanceOf(address(this)), 1 ether, "no extra lvlUSD");
        assertEq(collateral.balanceOf(address(this)), 10 ether - 0.5 ether - 0.50025 ether, "collateral kept");
    }
}
