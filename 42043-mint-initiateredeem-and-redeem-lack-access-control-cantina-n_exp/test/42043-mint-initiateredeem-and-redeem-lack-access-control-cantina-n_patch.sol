// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LevelMinting.initiateRedeem
// requires order.benefactor == msg.sender, the check Level shipped in commit 5afc1851.
// LevelMintingFixed is unchanged. The Exploit still deploys LevelMinting and sends
// the same order.
import {Exploit, Token, LevelMinting, Order, OrderType} from
    "../patch/src/test/42043-mint-initiateredeem-and-redeem-lack-access-control-cantina-n.sol";

// Patch verification for finding 42043 (initiateRedeem pays a victim's collateral
// to any caller). The control (the attack succeeds on the original code) is the
// PoC's own test, test/42043-mint-initiateredeem-and-redeem-lack-access-control-cantina-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract InitiateRedeemAccessPatchTest is Test {
    /// Same attack, patched minter: Bob names the victim as benefactor, the new
    /// check reverts, and both balances stay where the constructor left them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.lvlusd().balanceOf(address(e.victim())), 50 ether, "setup: victim holds 50 lvlUSD");
        assertEq(e.collateral().balanceOf(address(e.minting())), 50 ether, "setup: pool holds 50 stETH");
        assertEq(e.collateral().balanceOf(address(e)), 0, "setup: Bob holds no stETH");

        vm.expectRevert(bytes("benefactor"));
        e.run();

        assertEq(e.stolen(), 0, "no theft recorded");
        assertEq(e.collateral().balanceOf(address(e)), 0, "Bob still holds no stETH");
        assertEq(e.lvlusd().balanceOf(address(e.victim())), 50 ether, "victim keeps 50 lvlUSD");
        assertEq(e.collateral().balanceOf(address(e.minting())), 50 ether, "pool keeps 50 stETH");
    }

    /// A holder who is the benefactor can still redeem. Collateral is still paid
    /// to order.beneficiary, including when that address is not the holder.
    function test_patched_holderRedeemStillPays() public {
        Token lvl = new Token("lvlUSD");
        Token col = new Token("stETH");
        LevelMinting minting = new LevelMinting(lvl, col);
        address holder = address(0xA11CE);
        address friend = address(0xBEEF);

        lvl.mint(holder, 50 ether);
        col.mint(address(minting), 50 ether);
        vm.startPrank(holder);
        lvl.approve(address(minting), 50 ether);
        minting.initiateRedeem(
            Order({
                order_type: OrderType.REDEEM,
                nonce: 4,
                benefactor: holder,
                beneficiary: holder,
                collateral_asset: address(col),
                lvlusd_amount: 50 ether,
                collateral_amount: 50 ether
            })
        );
        vm.stopPrank();

        assertEq(col.balanceOf(holder), 50 ether, "self redeem pays the holder 50 stETH");
        assertEq(lvl.balanceOf(holder), 0, "holder lvlUSD spent");
        assertEq(col.balanceOf(address(minting)), 0, "pool paid out");

        lvl.mint(holder, 50 ether);
        col.mint(address(minting), 50 ether);
        vm.startPrank(holder);
        lvl.approve(address(minting), 50 ether);
        minting.initiateRedeem(
            Order({
                order_type: OrderType.REDEEM,
                nonce: 5,
                benefactor: holder,
                beneficiary: friend,
                collateral_asset: address(col),
                lvlusd_amount: 50 ether,
                collateral_amount: 50 ether
            })
        );
        vm.stopPrank();

        assertEq(col.balanceOf(friend), 50 ether, "beneficiary other than the caller still receives 50 stETH");
        assertEq(lvl.balanceOf(holder), 0, "holder lvlUSD spent again");
        assertEq(col.balanceOf(holder), 50 ether, "holder's earlier payout stays");
        assertEq(col.balanceOf(address(minting)), 0, "pool paid the friend");
    }
}
