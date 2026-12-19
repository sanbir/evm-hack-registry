// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched UniswapImplementation records the user who called the locker, and
// removeLiquidity unlocks with a negative delta, then forwards both tokens.
// ImplementationFixed is unchanged. The control is the PoC's own test.
import {Exploit, Erc20, PoolManager, UniswapImplementation, Locker, Peripheral} from
    "../patch/src/test/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc.sol";

contract Finding41746PatchTest is Test {
    /// Same initialize as Exploit.run(). A stranger cannot take the position.
    /// The initializer can, and both token balances come back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.weth().balanceOf(address(e)), 10 ether, "start weth");
        assertEq(e.col().balanceOf(address(e)), 10 ether, "start col");
        assertEq(e.weth().balanceOf(address(e.pool())), 0, "start pool");

        e.run();

        assertEq(e.impl().initializer(), address(e), "user is the initializer");
        assertEq(e.pool().liquidityOf(address(e.impl())), 10 ether, "implementation owns it");
        assertEq(e.weth().balanceOf(address(e.pool())), 10 ether, "10 WETH deposited");
        assertEq(e.col().balanceOf(address(e.pool())), 10 ether, "10 collection deposited");
        assertEq(e.weth().balanceOf(address(e)), 0, "user not yet paid");

        UniswapImplementation impl = e.impl();
        vm.expectRevert(bytes("initializer"));
        vm.prank(address(0xBEEF));
        impl.removeLiquidity();
        assertEq(e.weth().balanceOf(address(e.pool())), 10 ether, "stranger left the deposit");

        vm.prank(address(e));
        impl.removeLiquidity();

        assertEq(e.weth().balanceOf(address(e.pool())), 0, "pool weth empty");
        assertEq(e.col().balanceOf(address(e.pool())), 0, "pool col empty");
        assertEq(e.pool().liquidityOf(address(e.impl())), 0, "position closed");
        assertEq(e.weth().balanceOf(address(e)), 10 ether, "user weth back");
        assertEq(e.col().balanceOf(address(e)), 10 ether, "user col back");
        console2.log("pool weth", e.weth().balanceOf(address(e.pool())));
        console2.log("pool col", e.col().balanceOf(address(e.pool())));
        console2.log("user weth", e.weth().balanceOf(address(e)));
        console2.log("user col", e.col().balanceOf(address(e)));
        console2.log("liquidity", e.pool().liquidityOf(address(e.impl())));
    }

    /// An honest initializer still supplies both sides, a different peripheral
    /// still cannot pull them, and removeLiquidity returns both balances.
    function test_patched_initializerCanWithdraw() public {
        Erc20 weth = new Erc20("WETH");
        Erc20 col = new Erc20("COLL");
        PoolManager pool = new PoolManager(weth, col);
        UniswapImplementation impl = new UniswapImplementation(pool, weth, col);
        Locker locker = new Locker(impl, weth, col);
        impl.setLocker(address(locker));
        Peripheral peripheral = new Peripheral(pool);

        weth.mint(address(this), 10 ether);
        col.mint(address(this), 10 ether);
        weth.approve(address(locker), 10 ether);
        col.approve(address(locker), 10 ether);
        locker.initializeCollection(10 ether, 10 ether);

        assertEq(impl.initializer(), address(this), "initializer");
        assertEq(impl.deposited0(), 10 ether, "deposited");
        assertEq(pool.liquidityOf(address(impl)), 10 ether, "position");
        assertEq(weth.balanceOf(address(pool)), 10 ether, "pool weth");
        assertEq(col.balanceOf(address(pool)), 10 ether, "pool col");
        assertEq(weth.balanceOf(address(this)), 0, "paid weth");
        assertEq(col.balanceOf(address(this)), 0, "paid col");

        vm.expectRevert(bytes("not owner"));
        peripheral.pull();
        assertEq(weth.balanceOf(address(pool)), 10 ether, "peripheral left weth");

        vm.expectRevert(bytes("initializer"));
        vm.prank(address(peripheral));
        impl.removeLiquidity();

        impl.removeLiquidity();
        assertEq(weth.balanceOf(address(pool)), 0, "weth returned");
        assertEq(col.balanceOf(address(pool)), 0, "col returned");
        assertEq(pool.liquidityOf(address(impl)), 0, "closed");
        assertEq(weth.balanceOf(address(this)), 10 ether, "weth back");
        assertEq(col.balanceOf(address(this)), 10 ether, "col back");
        console2.log("honest pool weth", weth.balanceOf(address(pool)));
        console2.log("honest user weth", weth.balanceOf(address(this)));
        console2.log("honest user col", col.balanceOf(address(this)));
    }
}
