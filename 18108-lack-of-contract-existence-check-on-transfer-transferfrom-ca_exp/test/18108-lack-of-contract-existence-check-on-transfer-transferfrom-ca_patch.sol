// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MesonPool._unsafeDepositToken
// requires the token address to hold code before the low-level transferFrom call, the
// Address.isContract check Meson added for TOB-MES-10. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, MesonPool, Usdc} from "../patch/src/test/18108-lack-of-contract-existence-check-on-transfer-transferfrom-ca.sol";

// Patch verification for finding 18108 (no contract existence check on transferFrom).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18108-lack-of-contract-existence-check-on-transfer-transferfrom-ca_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18108PatchTest is Test {
    /// Same attack, patched pool: posting against the codeless address reverts, so no
    /// credit is booked and the pool keeps its 1000 USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc usdc = e.usdc();
        MesonPool pool = e.pool();
        assertEq(usdc.balanceOf(address(pool)), 1000e6, "setup: pool liquidity");

        vm.expectRevert(bytes("The given token address is not a contract"));
        e.run();

        assertEq(pool.credit(address(e)), 0, "no phantom credit");
        assertEq(usdc.balanceOf(address(pool)), 1000e6, "pool keeps its USDC");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");

        console2.log("pool USDC after the blocked attack");
        console2.log(usdc.balanceOf(address(pool)));
    }

    /// An honest post with a real token still works: the transferFrom moves the USDC in,
    /// the credit matches, and withdraw pays it back out.
    function test_patched_realTokenDepositAndWithdrawStillWork() public {
        Usdc usdc = new Usdc();
        MesonPool pool = new MesonPool(usdc);
        address user = makeAddr("user");
        usdc.mint(user, 250e6);

        vm.startPrank(user);
        usdc.approve(address(pool), 250e6);
        pool.postSwap(address(usdc), 250e6);
        assertEq(pool.credit(user), 250e6, "credit booked");
        assertEq(usdc.balanceOf(address(pool)), 250e6, "USDC moved into the pool");
        assertEq(usdc.balanceOf(user), 0, "user paid");

        pool.withdraw(250e6);
        vm.stopPrank();

        assertEq(pool.credit(user), 0, "credit spent");
        assertEq(usdc.balanceOf(user), 250e6, "user withdrew");
        assertEq(usdc.balanceOf(address(pool)), 0, "pool paid out");

        console2.log("credit booked for a real 250 USDC deposit");
        console2.log(uint256(250e6));
    }

    /// A post without enough allowance still fails inside the token, as before.
    function test_patched_realTokenWithoutAllowanceReverts() public {
        Usdc usdc = new Usdc();
        MesonPool pool = new MesonPool(usdc);
        address user = makeAddr("user");
        usdc.mint(user, 250e6);

        vm.prank(user);
        vm.expectRevert(bytes("transferFrom failed"));
        pool.postSwap(address(usdc), 250e6);
        assertEq(pool.credit(user), 0, "no credit");
    }
}
