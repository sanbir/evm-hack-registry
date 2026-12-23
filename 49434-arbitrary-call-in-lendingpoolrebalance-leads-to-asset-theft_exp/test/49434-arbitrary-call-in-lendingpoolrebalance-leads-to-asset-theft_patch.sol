// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// - LendingPool.reBalance keeps its signature but rejects any non-empty `_swapData`. It calls
//   UniswapIntegration.swap() itself with the pool as recipient, counts what actually arrived
//   and reverts when nothing did (MixBytes' recommendation for finding 49434).
// - UniswapIntegration.swap() only accepts calls from its LendingPool, which binds itself once
//   in its constructor, so tokens the integration holds can only be paid out to the pool.
// Everything else, including the Exploit, is the vulnerable file.
import "../patch/src/test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.sol";

// Patch verification for finding 49434 (arbitrary call in LendingPool.reBalance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_exp.sol.
//
// Run offline: forge test --offline -vv
contract ArbitraryCallRebalancePatchTest is Test {
    address constant ATTACKER = address(0xBEEF);

    /// Same attack, patched pool: reBalance rejects the quoteExactInput calldata before any WETH
    /// moves, run() reverts and the supplied WETH stays in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        LendingPool pool = e.pool();
        // Supplier liquidity already in the pool before the attack.
        weth.mint(address(pool), 5 ether);

        vm.expectRevert(bytes("swap data not accepted"));
        e.run();

        assertEq(weth.balanceOf(address(pool)), 5 ether, "pool keeps the supplied WETH");
        assertEq(weth.balanceOf(address(e.uni())), 0, "nothing stuck in the integration");
        assertEq(weth.balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(weth.balanceOf(address(e)), 0, "exploit contract got nothing");
    }

    /// The attacker drops the calldata and picks the output token: a JUNK token they minted
    /// to the integration. reBalance sends the pool's 5 WETH to the
    /// integration and pays 5 JUNK back to the pool. The follow-up direct swap() that took the
    /// WETH in the vulnerable run now reverts, re-binding the integration reverts, and the
    /// attacker ends with no WETH.
    function test_patched_attackerChosenTokenOutCannotSweepIntegration() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        LendingPool pool = e.pool();
        UniswapIntegration uni = e.uni();
        weth.mint(address(pool), 5 ether);

        vm.startPrank(ATTACKER);
        Token junk = new Token("JUNK");
        junk.mint(address(uni), 5 ether);
        pool.reBalance(address(weth), address(junk), ATTACKER, 5 ether, false, "");

        vm.expectRevert(bytes("only pool"));
        uni.swap(address(weth), ATTACKER, 5 ether);

        vm.expectRevert(bytes("pool set"));
        uni.setPool(ATTACKER);
        vm.stopPrank();

        assertEq(uni.pool(), address(pool), "integration still bound to the pool");
        assertEq(weth.balanceOf(ATTACKER), 0, "attacker got no WETH");
        assertEq(weth.balanceOf(address(uni)), 5 ether, "the swap input sits in the integration, out of the attacker's reach");
        assertEq(junk.balanceOf(address(pool)), 5 ether, "the swap output went to the pool");
    }

    /// The same attack with empty calldata and the exploit's own output token (WETH): the
    /// hard-coded swap pays the 5 WETH straight back to the pool and the direct swap() reverts.
    function test_patched_rebalanceLeavesNothingToSweep() public {
        Exploit e = new Exploit();
        Token weth = e.weth();
        LendingPool pool = e.pool();
        UniswapIntegration uni = e.uni();
        weth.mint(address(pool), 5 ether);

        vm.prank(ATTACKER);
        pool.reBalance(address(weth), address(weth), ATTACKER, 5 ether, false, "");
        assertEq(weth.balanceOf(address(uni)), 0, "integration holds nothing after reBalance");
        assertEq(weth.balanceOf(address(pool)), 5 ether, "the swap output came back to the pool");
        assertEq(pool.decodedOut(), 5 ether, "amount out is what arrived");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("only pool"));
        uni.swap(address(weth), ATTACKER, 5 ether);
        assertEq(weth.balanceOf(ATTACKER), 0, "attacker got nothing");
    }

    /// An honest rebalance still works: 5 WETH goes to the integration as the swap input, 5 DAI
    /// comes back to the pool, any caller-supplied calldata (even a well-formed swap() call)
    /// reverts, a swap that returns nothing reverts, and nobody else can take the WETH the
    /// integration received.
    function test_patched_rebalanceSwapsAndRejectsCalldata() public {
        Token weth = new Token("WETH");
        Token dai = new Token("DAI");
        UniswapIntegration uni = new UniswapIntegration();
        LendingPool pool = new LendingPool(weth, uni);
        assertEq(uni.pool(), address(pool), "the pool binds the integration on deployment");
        weth.mint(address(pool), 10 ether);
        dai.mint(address(uni), 100 ether); // integration liquidity in the output token

        bytes memory swapCall = abi.encodeWithSelector(uni.swap.selector, address(weth), address(this), 5 ether);
        vm.expectRevert(bytes("swap data not accepted"));
        pool.reBalance(address(weth), address(dai), address(this), 5 ether, false, swapCall);

        vm.expectRevert(bytes("no output"));
        pool.reBalance(address(weth), address(dai), address(this), 0, false, "");

        pool.reBalance(address(weth), address(dai), address(this), 5 ether, false, "");
        assertEq(pool.decodedOut(), 5 ether, "amount out recorded");
        assertEq(dai.balanceOf(address(pool)), 5 ether, "pool received DAI");
        assertEq(weth.balanceOf(address(pool)), 5 ether, "pool sent 5 of its 10 WETH");
        assertEq(weth.balanceOf(address(uni)), 5 ether, "integration received the WETH input");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("only pool"));
        uni.swap(address(weth), ATTACKER, 5 ether);
        assertEq(weth.balanceOf(ATTACKER), 0, "a third party cannot take the swap input");
    }
}
