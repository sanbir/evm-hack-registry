// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenManager._transfer passes
// the token, `_token`, to CapitalPool.approve instead of `address(this)`, as the CodeHawks
// report recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/38064-native-token-withdrawal-fails-until-manually-approved-codeha.sol";

// Patch verification for finding 38064 (Tadle TokenManager._transfer approves the wrong address).
// The control (the withdrawal reverts ApproveFailed on the original code) is the PoC's own test,
// test/38064-native-token-withdrawal-fails-until-manually-approved-codeha_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38064PatchTest is Test {
    /// Same run, patched manager: the pool approves the manager on WETH, the withdrawal pays
    /// the 1000 WETH out, so the run's check that the withdrawal reverted fails with "paid".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        CapitalPool pool = e.pool();
        TokenManager mgr = e.mgr();

        vm.expectRevert(bytes("paid"));
        e.run();

        // The run was rolled back as a whole: nothing was minted or credited.
        assertEq(token.balanceOf(address(pool)), 0, "nothing stuck in the pool");
        assertEq(mgr.makerRefund(address(e)), 0, "no refund credited");
        assertFalse(e.withdrawReverted(), "flag never set");

        // The same steps the run takes, outside its require: the withdrawal now pays out.
        address maker = makeAddr("maker");
        token.mint(maker, 1000 ether);
        vm.startPrank(maker);
        token.approve(address(mgr), 1000 ether);
        mgr.credit(maker, 1000 ether);
        assertEq(token.balanceOf(address(pool)), 1000 ether, "refund pulled into the pool");
        assertEq(token.allowance(address(pool), address(mgr)), 0, "pool has not approved the manager yet");
        mgr.withdraw(address(token));
        vm.stopPrank();

        assertEq(token.balanceOf(maker), 1000 ether, "maker paid");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        assertEq(mgr.makerRefund(maker), 0, "refund cleared");
        assertEq(token.allowance(address(pool), address(mgr)), type(uint256).max - 1000 ether, "pool approved the manager on WETH");
        console2.log("patched: maker received");
        console2.log(token.balanceOf(maker));
    }

    /// The patched manager still serves several makers: the first withdrawal sets the pool's
    /// allowance on the token, later withdrawals skip the approve and pay from it, and a maker
    /// with no refund still cannot withdraw.
    function test_patched_withdrawalsPayEveryMaker() public {
        Token token = new Token();
        CapitalPool pool = new CapitalPool();
        TokenManager mgr = new TokenManager(token, pool);
        pool.setManager(address(mgr));

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(address(this), 300 ether);
        token.approve(address(mgr), 300 ether);
        mgr.credit(alice, 100 ether);
        mgr.credit(bob, 200 ether);
        assertEq(token.balanceOf(address(pool)), 300 ether, "pool holds both refunds");

        vm.prank(alice);
        mgr.withdraw(address(token));
        assertEq(token.balanceOf(alice), 100 ether, "alice paid");
        assertEq(token.allowance(address(pool), address(mgr)), type(uint256).max - 100 ether, "approved once, on the token");

        vm.prank(bob);
        mgr.withdraw(address(token));
        assertEq(token.balanceOf(bob), 200 ether, "bob paid");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");

        vm.prank(alice);
        vm.expectRevert(bytes("none"));
        mgr.withdraw(address(token));

        // Only the manager can make the pool approve.
        vm.expectRevert(bytes("mgr"));
        pool.approve(address(token));
    }
}
