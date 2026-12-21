// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched BeraBitcoin: transferFrom also reverts when `from` is blacklisted
// (Shieldify H-01). The original test file is the control on the unpatched source.
import "../patch/src/test/55100-h-01-blacklisted-user-can-transfer-tokens-via-approved-addre.sol";

contract BeraBitcoinBlacklistPatchTest is Test {
    /// Same attack as Exploit.run. transferFrom reverts, the holder keeps 1000,
    /// and the spender receives nothing.
    function test_patched_exploitBlocked() public {
        BeraBitcoin token = new BeraBitcoin();
        Holder holder = new Holder();
        token.mint(address(holder), 1000 ether);
        holder.approve(token, address(this), 1000 ether);
        token.setBlacklist(address(holder), true);

        assertFalse(holder.send(token, address(this), 1000 ether), "direct transfer still blocked");
        assertEq(token.balanceOf(address(holder)), 1000 ether, "balance after direct transfer");
        assertEq(token.balanceOf(address(this)), 0, "direct transfer paid nothing");

        vm.expectRevert(BeraBitcoin.AccountIsBlacklisted.selector);
        token.transferFrom(address(holder), address(this), 1000 ether);

        assertEq(token.balanceOf(address(holder)), 1000 ether, "1000 stayed");
        assertEq(token.balanceOf(address(this)), 0, "spender got nothing");
        assertEq(token.allowance(address(holder), address(this)), 1000 ether, "allowance not spent");
        assertTrue(token.isBlacklisted(address(holder)), "holder still blacklisted");
        console2.log("holder balance", token.balanceOf(address(holder)));
        console2.log("spender balance", token.balanceOf(address(this)));

        Exploit e = new Exploit();
        vm.expectRevert(BeraBitcoin.AccountIsBlacklisted.selector);
        e.run();
        assertEq(e.stolen(), 0, "stolen stayed 0");
        assertFalse(e.directMoved(), "directMoved stayed false");
        assertEq(e.token().balanceOf(address(this)), 0, "run paid out nothing");
        assertEq(e.token().balanceOf(address(e.holder())), 0, "run rolled the mint back");
    }

    /// A holder who is not blacklisted can still transfer and transferFrom,
    /// including through an unlimited allowance. Blacklisting the caller still
    /// blocks that caller's own transfer.
    function test_patched_honestTransferFromSucceeds() public {
        BeraBitcoin token = new BeraBitcoin();
        Holder holder = new Holder();
        address bob = address(0xB0B);
        token.mint(address(holder), 1000 ether);

        holder.approve(token, address(this), 400 ether);
        assertTrue(token.transferFrom(address(holder), bob, 400 ether));
        assertEq(token.balanceOf(bob), 400 ether, "bob received 400");
        assertEq(token.balanceOf(address(holder)), 600 ether, "holder keeps 600");
        assertEq(token.allowance(address(holder), address(this)), 0, "allowance spent");

        assertTrue(holder.send(token, bob, 100 ether), "direct transfer works");
        assertEq(token.balanceOf(address(holder)), 500 ether, "holder keeps 500");
        assertEq(token.balanceOf(bob), 500 ether, "bob holds 500");

        token.setBlacklist(address(0xBEEF), true);
        holder.approve(token, address(this), type(uint256).max);
        assertTrue(token.transferFrom(address(holder), bob, 50 ether));
        assertEq(token.allowance(address(holder), address(this)), type(uint256).max, "max allowance unchanged");
        assertEq(token.balanceOf(address(holder)), 450 ether, "holder keeps 450");
        assertEq(token.balanceOf(bob), 550 ether, "bob holds 550");

        token.setBlacklist(address(this), true);
        vm.expectRevert(BeraBitcoin.AccountIsBlacklisted.selector);
        token.transfer(bob, 1);
        assertEq(token.balanceOf(address(this)), 0, "caller sent nothing");
        assertEq(token.balanceOf(address(holder)), 450 ether, "holder unchanged");
        console2.log("bob balance", token.balanceOf(bob));
        console2.log("holder balance", token.balanceOf(address(holder)));
    }
}
