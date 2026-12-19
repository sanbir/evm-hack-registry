// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): launchGroupCoinToUniswapV3
// reverts when commitLaunch[tokenId] is 0, the Pashov C-02 recommendation. Everything
// else is the vulnerable file, including Exploit.run.
import "../patch/src/test/41350-c-02-tokens-can-be-launched-to-uniswap-v3-anytime-allowing-t.sol";

// Patch verification for finding 41350 (GroupcoinFactory.launchGroupCoinToUniswapV3).
// The control (the 2 ETH leaves on the original code) is the PoC's own test,
// test/41350-c-02-tokens-can-be-launched-to-uniswap-v3-anytime-allowing-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41350PatchTest is Test {
    /// Same run, patched factory: the unset commit reverts and the 2 ETH stays put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eth eth = e.eth();
        GroupcoinFactory factory = e.factory();

        vm.expectRevert(GroupcoinFactory.CantLaunchPoolYet.selector);
        e.run();

        assertEq(factory.drained(), 0, "nothing drained");
        assertEq(eth.balanceOf(address(factory)), 2 ether, "factory keeps the 2 ETH");
        assertEq(eth.balanceOf(address(e)), 0, "caller received nothing");
        assertEq(factory.nextId(), 0, "the launch id was rolled back");
        assertEq(factory.commitLaunch(1), 0, "commit still unset");

        console2.log("patched drained");
        console2.log(factory.drained());
        console2.log("factory ETH");
        console2.log(eth.balanceOf(address(factory)));
    }

    /// An honest launch still waits one block after enable, then transfers the 2 ETH.
    /// A commit that was never written stays blocked even many blocks later.
    function test_patched_enabledLaunchSucceedsNextBlock() public {
        Eth eth = new Eth();
        GroupcoinFactory factory = new GroupcoinFactory(eth);
        eth.mint(address(factory), 2 ether);

        uint256 tokenId = factory.launchGroupCoin();
        assertEq(tokenId, 1);
        assertEq(factory.commitLaunch(tokenId), 0);

        vm.roll(block.number + 10);
        vm.expectRevert(GroupcoinFactory.CantLaunchPoolYet.selector);
        factory.launchGroupCoinToUniswapV3(tokenId);
        assertEq(eth.balanceOf(address(factory)), 2 ether, "unset commit keeps the 2 ETH");
        assertEq(factory.drained(), 0);

        factory.enableUniswapV3Launch(tokenId);
        // Snapshot the mapping, not block.number. via-IR treats block.number as
        // invariant inside a transaction, so a local copied from it is folded
        // back into block.number and vm.roll makes the later compare lie.
        uint256 committed = factory.commitLaunch(tokenId);
        assertEq(committed, block.number, "enable stores this block");
        assertGt(committed, 0);

        vm.expectRevert(GroupcoinFactory.CantLaunchPoolYet.selector);
        factory.launchGroupCoinToUniswapV3(tokenId);
        assertEq(eth.balanceOf(address(factory)), 2 ether, "same block still blocked");
        assertEq(factory.drained(), 0);

        vm.roll(committed + 1);
        factory.launchGroupCoinToUniswapV3(tokenId);
        assertEq(factory.drained(), 2 ether, "launched");
        assertEq(eth.balanceOf(address(this)), 2 ether, "caller receives the liquidity ETH");
        assertEq(eth.balanceOf(address(factory)), 0, "factory paid out");
        assertEq(factory.commitLaunch(tokenId), committed, "commit unchanged");

        console2.log("honest launch drained");
        console2.log(factory.drained());
        console2.log("committed block");
        console2.log(committed);
    }
}
