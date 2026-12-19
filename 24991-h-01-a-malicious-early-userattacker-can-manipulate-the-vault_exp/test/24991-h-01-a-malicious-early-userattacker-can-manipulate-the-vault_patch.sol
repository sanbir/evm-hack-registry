// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
// Patched AaveV3YieldSource: the useOffset == false path (what Exploit deploys)
// uses PoolTogether PR 15's token-unit pricePerShare and rejects a 0-share
// mint or burn. The useOffset == true branch is unchanged.
import {
    AToken,
    AaveV3YieldSource,
    Exploit,
    MockPool,
    Underlying,
    Victim
} from "../patch/src/test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault.sol";

// The control (the attack succeeds on the original code) is
// test/24991-h-01-a-malicious-early-userattacker-can-manipulate-the-vault_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding24991PatchTest is Test {
    uint256 internal constant DONATION = 10_000 ether;
    uint256 internal constant VICTIM_DEPOSIT = 9_999 ether;

    /// Same Exploit.run(): the 9,999 deposit is refused before tokens move.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("AaveV3YS/shares-gt-zero"));
        e.run();
        assertEq(e.profit(), 0, "run reverted before profit");
        assertEq(address(e.ys()), address(0), "vault creation rolled back with run()");

        // The same calls, outside run(), so the victim's balance can be read.
        Underlying underlying = new Underlying();
        AToken aToken = new AToken();
        MockPool pool = new MockPool(underlying, aToken);
        AaveV3YieldSource ys = new AaveV3YieldSource(underlying, aToken, pool, false);
        Victim victim = new Victim();

        underlying.mint(address(this), 1 + DONATION);
        underlying.mint(address(victim), VICTIM_DEPOSIT);

        underlying.approve(address(ys), 1);
        ys.supplyTokenTo(1, address(this));
        assertEq(ys.balanceOf(address(this)), 1, "first share");

        underlying.approve(address(pool), DONATION);
        pool.supply(address(underlying), DONATION, address(this));
        aToken.transfer(address(ys), DONATION);

        vm.expectRevert(bytes("AaveV3YS/shares-gt-zero"));
        victim.deposit(ys, VICTIM_DEPOSIT);

        assertEq(ys.balanceOf(address(victim)), 0, "victim minted nothing");
        assertEq(underlying.balanceOf(address(victim)), VICTIM_DEPOSIT, "victim kept 9,999");
        assertEq(underlying.balanceOf(address(pool)), 1 + DONATION, "pool did not take the 9,999");
        assertEq(ys.balanceOf(address(this)), 1, "attacker still has only the 1 share");

        vm.expectRevert(bytes("AaveV3YS/shares-gt-zero"));
        ys.redeemToken(VICTIM_DEPOSIT);
        assertEq(underlying.balanceOf(address(this)), 0, "attacker redeemed nothing");

        console.log("victim underlying", underlying.balanceOf(address(victim)));
        console.log("pool underlying", underlying.balanceOf(address(pool)));
        console.log("attacker shares", ys.balanceOf(address(this)));
    }

    /// Honest supply and redeem on the patched path (useOffset = false) stay 1:1.
    function test_patched_depositAndRedeem() public {
        Underlying underlying = new Underlying();
        AToken aToken = new AToken();
        MockPool pool = new MockPool(underlying, aToken);
        AaveV3YieldSource ys = new AaveV3YieldSource(underlying, aToken, pool, false);

        address alice = address(0xA11CE);
        underlying.mint(address(this), 1_000 ether);
        underlying.mint(alice, 500 ether);
        underlying.approve(address(ys), type(uint256).max);
        vm.prank(alice);
        underlying.approve(address(ys), type(uint256).max);

        ys.supplyTokenTo(1_000 ether, address(this));
        assertEq(ys.balanceOf(address(this)), 1_000 ether, "first deposit 1:1");

        vm.prank(alice);
        ys.supplyTokenTo(500 ether, alice);
        assertEq(ys.balanceOf(alice), 500 ether, "second deposit 1:1");
        assertEq(ys.totalSupply(), 1_500 ether, "supply");

        uint256 before = underlying.balanceOf(address(this));
        ys.redeemToken(400 ether);
        assertEq(underlying.balanceOf(address(this)) - before, 400 ether, "redeemed 400");
        assertEq(ys.balanceOf(address(this)), 600 ether, "burned 400 shares");
        assertEq(ys._sharesToToken(ys.balanceOf(alice)), 500 ether, "alice still has 500");
        assertEq(underlying.balanceOf(alice), 0, "alice's tokens are in the vault");

        console.log("redeemer underlying gained", underlying.balanceOf(address(this)) - before);
        console.log("alice shares", ys.balanceOf(alice));
        console.log("alice assets", ys._sharesToToken(ys.balanceOf(alice)));
    }
}
