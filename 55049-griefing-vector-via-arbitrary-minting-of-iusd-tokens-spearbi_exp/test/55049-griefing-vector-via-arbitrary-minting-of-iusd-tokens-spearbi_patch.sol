// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: restrictActionUntil does not store a lock, and _update does not
// enforce one. InfiniFi removed ActionRestriction from iUSD (Spearbit fix log,
// commit e893df4). The Exploit and its run() are otherwise the original.
import {
    Exploit,
    ReceiptToken,
    InfiniFiGateway,
    MockUSDC,
    Victim
} from "../patch/src/test/55049-griefing-vector-via-arbitrary-minting-of-iusd-tokens-spearbi.sol";

// The control (the dust mint freezes redeem on the original code) is
// test/55049-griefing-vector-via-arbitrary-minting-of-iusd-tokens-spearbi_exp.sol.
//
// Run offline: forge test --offline -vv
contract InfiniFiMintGriefPatchTest is Test {
    /// Same run, patched token: the lock is not stored, redeem pays the victim,
    /// and run() reverts on its own check that restrictedUntil is block.timestamp + 1.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("lock"));
        e.run();

        MockUSDC usdc = e.usdc();
        InfiniFiGateway gateway = e.gateway();
        ReceiptToken iusd = e.iusd();
        Victim victim = e.victim();

        // The reverted run left no balances and no lock.
        assertEq(usdc.balanceOf(address(gateway)), 0, "gateway not left holding USDC");
        assertEq(usdc.balanceOf(address(victim)), 0, "victim not left funded");
        assertEq(iusd.restrictedUntil(address(victim)), 0, "no lock after revert");
        assertEq(iusd.balanceOf(address(victim)), 0, "no iUSD after revert");

        // Same economic steps, without the exploit's assertions.
        usdc.mint(address(victim), 1000 ether);
        victim.deposit(usdc, gateway, 1000 ether);
        usdc.mint(address(this), 1);
        usdc.approve(address(gateway), 1);
        gateway.mint(address(victim), 1);

        assertEq(iusd.balanceOf(address(victim)), 1000 ether + 1, "dust credited");
        assertEq(iusd.restrictedUntil(address(victim)), 0, "recipient not locked");
        assertEq(gateway.collateralRatio(), 1e18, "still backed");

        uint256 out = victim.redeem(gateway, 1000 ether);
        assertEq(out, 1000 ether, "redeemed the position");
        assertEq(usdc.balanceOf(address(victim)), 1000 ether, "victim paid");
        assertEq(usdc.balanceOf(address(gateway)), 1, "only the 1 wei remains");
        assertEq(iusd.balanceOf(address(victim)), 1, "dust iUSD left with the victim");
        console2.log("victim USDC after dust mint and redeem", usdc.balanceOf(address(victim)));
        console2.log("gateway USDC left", usdc.balanceOf(address(gateway)));
        console2.log("restrictedUntil", iusd.restrictedUntil(address(victim)));
    }

    /// A depositor can mint and redeem in full, including in the same block, and a
    /// non-minter still cannot mint or call the lock setter.
    function test_patched_depositRedeemAndSelfMint() public {
        Exploit e = new Exploit();
        MockUSDC usdc = e.usdc();
        InfiniFiGateway gateway = e.gateway();
        ReceiptToken iusd = e.iusd();
        Victim victim = e.victim();

        vm.expectRevert(bytes("minter"));
        iusd.mint(address(this), 1);
        vm.expectRevert(bytes("minter"));
        iusd.restrictActionUntil(address(victim), block.timestamp + 1);

        usdc.mint(address(victim), 1000 ether);
        victim.deposit(usdc, gateway, 1000 ether);
        assertEq(iusd.restrictedUntil(address(victim)), 0, "deposit did not lock");
        assertEq(gateway.collateralRatio(), 1e18, "ratio after deposit");
        uint256 out = victim.redeem(gateway, 1000 ether);
        assertEq(out, 1000 ether, "full redeem");
        assertEq(usdc.balanceOf(address(victim)), 1000 ether, "round trip");
        assertEq(iusd.balanceOf(address(victim)), 0, "iUSD cleared");
        assertEq(gateway.collateral(), 0, "collateral cleared");
        assertEq(usdc.balanceOf(address(gateway)), 0, "gateway empty");

        usdc.mint(address(this), 5 ether);
        usdc.approve(address(gateway), 5 ether);
        uint256 minted = gateway.mintSelf(5 ether);
        assertEq(minted, 5 ether, "self mint amount");
        assertEq(iusd.balanceOf(address(this)), 5 ether, "self balance");
        assertEq(iusd.restrictedUntil(address(this)), 0, "caller not locked");
        iusd.approve(address(gateway), 5 ether);
        uint256 back = gateway.redeem(5 ether);
        assertEq(back, 5 ether, "same-block redeem");
        assertEq(usdc.balanceOf(address(this)), 5 ether, "usdc returned");
        assertEq(gateway.collateral(), 0, "collateral back to zero");
        console2.log("self redeem", back);
    }
}
