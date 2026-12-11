// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Hook.onAfterSwap computes the
// admin cut as hookFee * quantAMMFeeTake / WAD, the formula QuantAMM shipped in commit
// c742f09 ("H-06 admin fee divide"). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import {Exploit, ERC20, Router, Hook} from
    "../patch/src/test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro.sol";

// Patch verification for finding 49683 (UpliftOnlyExample admin fee divides before multiplying).
// The control (the admin takes the whole fee on the original code) is the PoC's own test,
// test/49683-loss-of-fees-for-router-upliftonlyexample-due-to-division-ro_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49683PatchTest is Test {
    /// Same run, patched hook: the 60% take pays the admin 600, so the exploit's check
    /// that the admin got the whole 1000 fails and the settlement is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Hook hook = e.hook();
        ERC20 token = e.token();
        address router = address(e.router());

        vm.expectRevert(bytes("admin took 1000"));
        e.run();

        // Nothing was settled: the hook still holds the fee, neither payee was paid.
        assertEq(token.balanceOf(address(hook)), 1000 ether, "fee still in hook");
        assertEq(token.balanceOf(address(e)), 0, "admin not paid the whole fee");
        assertEq(token.balanceOf(router), 0, "router untouched");
        assertEq(hook.adminFee(), 0, "no admin fee recorded");

        // The same state settles 60/40 on the patched hook.
        hook.onAfterSwap();
        assertEq(hook.adminFee(), 600 ether, "admin fee 60%");
        assertEq(hook.ownerFee(), 400 ether, "router fee 40%");
        assertEq(token.balanceOf(address(e)), 600 ether, "admin balance");
        assertEq(token.balanceOf(router), 400 ether, "router balance");
        console2.log("patched admin fee", hook.adminFee());
        console2.log("patched router fee", hook.ownerFee());
    }

    /// The patched split matches hookFee * take / 1e18 across the report's table, including the
    /// rows the floored divisor broke (30%, 40%, 50.01%, 90%) and the 0% / 100% edges.
    function test_patched_feeSplitMatchesTake() public {
        _checkSplit(0, 0, 1000 ether);
        _checkSplit(0.1 ether, 100 ether, 900 ether);
        _checkSplit(0.3 ether, 300 ether, 700 ether);
        _checkSplit(0.4 ether, 400 ether, 600 ether);
        _checkSplit(0.5 ether, 500 ether, 500 ether);
        _checkSplit(0.5001 ether, 500.1 ether, 499.9 ether);
        _checkSplit(0.6 ether, 600 ether, 400 ether);
        _checkSplit(0.9 ether, 900 ether, 100 ether);
        _checkSplit(1 ether, 1000 ether, 0);
    }

    /// The fixed-mode branch (already multiply-first in the PoC) is unchanged and agrees with
    /// the patched default branch.
    function test_patched_fixedModeUnchanged() public {
        ERC20 token = new ERC20();
        Router router = new Router();
        Hook hook = new Hook(token, address(this), address(router), 0.6 ether, true);
        token.mint(address(hook), 1000 ether);
        hook.onAfterSwap();
        assertEq(hook.adminFee(), 600 ether, "admin 60%");
        assertEq(hook.ownerFee(), 400 ether, "router 40%");
    }

    /// Fuzz: the two cuts always add up to the hook fee and the admin cut is the exact
    /// multiply-first share.
    function testFuzz_patched_splitConservesFee(uint256 fee, uint256 take) public {
        fee = bound(fee, 0, 1e30);
        take = bound(take, 0, 1 ether);
        ERC20 token = new ERC20();
        Router router = new Router();
        Hook hook = new Hook(token, address(this), address(router), take, false);
        token.mint(address(hook), fee);
        hook.onAfterSwap();
        uint256 expectedAdmin = take > 0 ? fee * take / 1 ether : 0;
        assertEq(hook.adminFee(), expectedAdmin, "admin share");
        assertEq(hook.adminFee() + hook.ownerFee(), take > 0 ? fee : 0, "cuts add up");
        assertEq(token.balanceOf(address(this)) + token.balanceOf(address(router)), take > 0 ? fee : 0, "paid out");
    }

    function _checkSplit(uint256 take, uint256 admin, uint256 owner) internal {
        ERC20 token = new ERC20();
        Router router = new Router();
        address payee = makeAddr(string(abi.encodePacked("admin", vm.toString(take))));
        Hook hook = new Hook(token, payee, address(router), take, false);
        token.mint(address(hook), 1000 ether);
        hook.onAfterSwap();
        assertEq(hook.adminFee(), admin, "admin fee");
        assertEq(token.balanceOf(payee), admin, "admin paid");
        if (take > 0) {
            assertEq(hook.ownerFee(), owner, "owner fee");
            assertEq(token.balanceOf(address(router)), owner, "router paid");
        } else {
            // With a zero take the hook skips the split entirely and keeps the fee.
            assertEq(hook.ownerFee(), 0, "no split at 0% take");
            assertEq(token.balanceOf(address(hook)), 1000 ether, "fee stays in hook");
        }
    }
}
