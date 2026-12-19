// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): onlyMasterContractOwner
// requires msg.sender == owner when masterContract is zero, and the constructor
// assigns that owner to the protocol admin instead of msg.sender. Everything else
// is the vulnerable file, including FixedMintSaleBase and the Exploit.
import "../patch/src/test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb.sol";

// Patch verification for finding 27818 (unrestricted setVibeFees on MintSaleBase).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27818-unrestricted-access-to-the-setvibefees-function-in-mintsaleb_exp.sol.
//
// Run offline: forge test --offline -vv
contract MintSaleBasePatchTest is Test {
    /// Same attack, patched MintSaleBase: setVibeFees reverts with "not owner",
    /// so the 1 ETH is not taken and the seller is not zeroed out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MintSaleBase sale = e.sale();
        assertEq(sale.masterContract(), address(0), "implementation");
        assertTrue(sale.owner() != address(e), "deployer is not the owner");
        assertEq(sale.feeTake(), 0, "fee unset");

        vm.deal(address(this), 1 ether);
        uint256 buyerBefore = address(this).balance;
        vm.expectRevert(bytes("not owner"));
        e.run{value: 1 ether}();

        assertEq(address(this).balance, buyerBefore, "buyer keeps 1 ETH");
        assertEq(e.feeTaken(), 0, "no fee recorded");
        assertEq(e.sellerGot(), 0, "no seller record");
        assertEq(sale.vibeTreasury(), address(0), "treasury unset");
        assertEq(sale.feeTake(), 0, "feeTake stays 0");
        assertEq(sale.sellerProceeds(), 0, "seller proceeds stay 0");
        assertEq(address(sale).balance, 0, "sale holds nothing");
        assertEq(address(e).balance, 0, "attacker holds nothing");
        console2.log("patched attacker balance", address(e).balance);
        console2.log("patched feeTake", sale.feeTake());
        console2.log("patched seller proceeds", sale.sellerProceeds());
        console2.log("patched buyer balance", address(this).balance);
    }

    /// The protocol admin still sets a 500 bps fee. A 1 ETH buy then pays the
    /// treasury 0.05 ETH and leaves the seller 0.95 ETH. A non-owner cannot set fees.
    function test_patched_ownerFeeIsFivePercent() public {
        MintSaleBase sale = new MintSaleBase();
        address attacker = address(0xA11CE);
        vm.prank(attacker);
        vm.expectRevert(bytes("not owner"));
        sale.setVibeFees(attacker, 10000);
        assertEq(sale.feeTake(), 0, "attacker did not set the fee");
        assertEq(sale.vibeTreasury(), address(0), "attacker did not set the treasury");

        address treasury = address(0x7Eea);
        vm.deal(treasury, 0);
        vm.prank(sale.owner());
        sale.setVibeFees(treasury, 500);
        assertEq(sale.vibeTreasury(), treasury, "treasury");
        assertEq(sale.feeTake(), 500, "feeTake");

        vm.deal(address(this), 1 ether);
        sale.buy{value: 1 ether}();

        assertEq(treasury.balance, 0.05 ether, "protocol fee");
        assertEq(sale.sellerProceeds(), 0.95 ether, "seller");
        assertEq(address(sale).balance, 0.95 ether, "sale keeps the seller share");
        assertEq(attacker.balance, 0, "attacker");
        console2.log("owner treasury wei", treasury.balance);
        console2.log("owner seller wei", sale.sellerProceeds());
    }

    /// A clone whose masterContract is set still accepts fees only from that master's owner.
    function test_patched_masterOwnerCanSetFees() public {
        MintSaleBase master = new MintSaleBase();
        MintSaleBase sale = new MintSaleBase();
        vm.store(address(sale), bytes32(uint256(0)), bytes32(uint256(uint160(address(master)))));
        assertEq(sale.masterContract(), address(master), "clone points at the master");

        address attacker = address(0xA11CE);
        vm.prank(attacker);
        vm.expectRevert(bytes("not owner"));
        sale.setVibeFees(attacker, 10000);

        address treasury = address(0xBEEF);
        vm.prank(master.owner());
        sale.setVibeFees(treasury, 500);
        assertEq(sale.vibeTreasury(), treasury, "master owner set the treasury");
        assertEq(sale.feeTake(), 500, "master owner set the fee");
        console2.log("clone feeTake", sale.feeTake());
    }
}
