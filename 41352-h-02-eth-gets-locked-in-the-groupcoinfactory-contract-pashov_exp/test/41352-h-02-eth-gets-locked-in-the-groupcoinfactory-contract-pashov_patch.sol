// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GroupcoinFactory
// .launchGroupCoinToUniswapV3 deposits address(this).balance, not
// config.token1Amount. Everything else is the vulnerable file, including
// GroupcoinFactoryFixed and the Exploit run.
import "../patch/src/test/41352-h-02-eth-gets-locked-in-the-groupcoinfactory-contract-pashov.sol";

// Patch verification for finding 41352 (GroupcoinFactory locks ETH above token1Amount).
// The control (the dust stays on the original code) is the PoC's own test,
// test/41352-h-02-eth-gets-locked-in-the-groupcoinfactory-contract-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41352PatchTest is Test {
    /// Same run, patched factory: the wrap is the full payment, so the exploit's
    /// check that only 1 ETH was wrapped reverts and no dust is locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GroupcoinFactory factory = e.factory();
        WETH9 weth = e.weth();
        uint256 paid = e.PAID();
        vm.deal(address(this), paid);

        // PAID() is an external call; read it before expectRevert so it is not the expected call.
        vm.expectRevert(bytes("wrapped"));
        e.run{value: paid}();

        // The run was rolled back: the buyer keeps the payment, the factory holds nothing.
        assertEq(address(factory).balance, 0, "no dust locked");
        assertEq(weth.balanceOf(address(factory)), 0, "nothing wrapped");
        assertEq(address(this).balance, paid, "payment returned");
        console2.log("patched factory native after revert");
        console2.log(address(factory).balance);
    }

    /// An honest launch still wraps. Exactly token1Amount wraps 1 ETH. The report's
    /// 8,357,110-token payment wraps 1.001616692 ETH and leaves a zero native balance.
    /// A payment under token1Amount still reverts with short.
    function test_patched_launchWrapsTheFullPayment() public {
        WETH9 weth = new WETH9();
        GroupcoinFactory factory = new GroupcoinFactory(address(weth), 1 ether);
        vm.deal(address(this), 1 ether);
        factory.buy{value: 1 ether}(1, 1);
        factory.launchGroupCoinToUniswapV3(1);
        assertEq(address(factory).balance, 0, "exact: no native left");
        assertEq(weth.balanceOf(address(factory)), 1 ether, "exact: 1 ETH wrapped");

        WETH9 weth2 = new WETH9();
        GroupcoinFactory factory2 = new GroupcoinFactory(address(weth2), 1 ether);
        uint256 paid = 1 ether + 1616692000000000;
        vm.deal(address(this), paid);
        factory2.buy{value: paid}(1, 8_357_110);
        assertEq(address(factory2).balance, paid, "paid in");
        assertEq(factory2.raised(), paid, "raised");
        factory2.launchGroupCoinToUniswapV3(1);
        assertEq(address(factory2).balance, 0, "surplus wrapped, not locked");
        assertEq(weth2.balanceOf(address(factory2)), paid, "weth is the full payment");
        console2.log("patched launch wrapped");
        console2.log(weth2.balanceOf(address(factory2)));

        WETH9 weth3 = new WETH9();
        GroupcoinFactory factory3 = new GroupcoinFactory(address(weth3), 1 ether);
        vm.deal(address(this), 0.5 ether);
        factory3.buy{value: 0.5 ether}(1, 1);
        vm.expectRevert(bytes("short"));
        factory3.launchGroupCoinToUniswapV3(1);
        assertEq(address(factory3).balance, 0.5 ether, "short payment stays");
        assertEq(weth3.balanceOf(address(factory3)), 0, "short: nothing wrapped");
    }
}
