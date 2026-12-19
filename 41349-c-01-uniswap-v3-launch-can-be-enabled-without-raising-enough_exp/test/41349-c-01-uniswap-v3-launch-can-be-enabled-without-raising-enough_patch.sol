// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): enableUniswapV3Launch
// requires sold[tokenId] >= TOKENS_FOR_LIQUIDITY, the totalSupply gate from Pashov
// C-01 applied to this reduction. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough.sol";

// Patch verification for finding 41349 (launch gated on unit price, not tokens sold).
// The control (the launch takes 15 ETH from the other reserve on the original code)
// is the PoC's own test,
// test/41349-c-01-uniswap-v3-launch-can-be-enabled-without-raising-enough_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41349PatchTest is Test {
    /// Same run, patched factory: 820 sold is short of 835, so the launch reverts
    /// and the other reserve is not reduced.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GroupcoinFactory factory = e.factory();
        Token eth = e.eth();
        Pool pool = e.pool();
        assertEq(factory.otherRaised(), 0, "setup reserve");
        assertEq(eth.balanceOf(address(pool)), 0, "pool starts empty");
        assertFalse(factory.launched(), "not launched yet");

        vm.expectRevert(bytes("not enough sold"));
        e.run();

        assertFalse(factory.launched(), "launch did not commit");
        assertEq(eth.balanceOf(address(pool)), 0, "pool received nothing");
        assertEq(factory.otherRaised(), 0, "other reserve was not raided");
        assertEq(factory.sold(1), 0, "sale rolled back");
        assertEq(factory.raised(1), 0, "raise rolled back");
        assertEq(eth.balanceOf(address(factory)), 0, "factory holds no ETH");
        console2.log("patched pool");
        console2.log(eth.balanceOf(address(pool)));
        console2.log("patched otherRaised");
        console2.log(factory.otherRaised());
    }

    /// Buying the full 835 tokens launches from this token's own ETH. An early
    /// attempt at 820 reverts and leaves the other token's 20 ETH untouched.
    function test_patched_fullSaleLaunchesWithoutTheOtherReserve() public {
        Token eth = new Token("ETH");
        Pool pool = new Pool();
        GroupcoinFactory factory = new GroupcoinFactory(eth, pool);

        eth.mint(address(factory), 20 ether);
        factory.creditOther(20 ether);
        eth.mint(address(this), 835 ether);
        eth.approve(address(factory), 835 ether);

        factory.buy(1, 820);
        assertEq(factory.getUnitPrice(1), 820, "unit price still tracks tokens sold");
        assertEq(factory.THRESHOLD_PRICE(), 820, "threshold constant unchanged");
        assertEq(factory.sold(1), 820, "820 sold");
        assertEq(factory.raised(1), 820 ether, "820 ETH raised");

        vm.expectRevert(bytes("not enough sold"));
        factory.enableUniswapV3Launch(1);
        assertFalse(factory.launched(), "early launch did not commit");
        assertEq(factory.otherRaised(), 20 ether, "other reserve still 20");
        assertEq(eth.balanceOf(address(pool)), 0, "pool still empty");
        assertEq(eth.balanceOf(address(factory)), 840 ether, "820 plus the other 20");

        factory.buy(1, 15);
        assertEq(factory.sold(1), 835, "835 sold");
        assertEq(factory.raised(1), 835 ether, "835 ETH raised");
        factory.enableUniswapV3Launch(1);

        assertTrue(factory.launched(), "launched");
        assertEq(factory.raised(1), 0, "this raise was consumed");
        assertEq(factory.sold(1), 835, "sold amount kept");
        assertEq(factory.otherRaised(), 20 ether, "other reserve intact");
        assertEq(eth.balanceOf(address(pool)), 835 ether, "pool funded from this token");
        assertEq(eth.balanceOf(address(factory)), 20 ether, "factory still holds the other 20");

        vm.expectRevert(bytes("closed"));
        factory.buy(1, 1);

        console2.log("honest pool");
        console2.log(eth.balanceOf(address(pool)));
        console2.log("honest otherRaised");
        console2.log(factory.otherRaised());
    }
}
