// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): createCrossChainERC20DAO
// stores intendedOwner as ccDetails.ownerAddress. Everything else is the vulnerable
// file, including Exploit.run and the checks that still expect the deployer.
import "../patch/src/test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o.sol";

// Patch verification for finding 41382 (cross-chain owner fees addressed to the
// LayerZero deployer). The control (the 0.1 ETH fee sticks on the original code)
// is the PoC's own test,
// test/41382-c-01-the-layerzero-implementation-contract-is-the-receiver-o_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41382PatchTest is Test {
    /// Same run, patched factory: ownerOf is the DAO creator, so Exploit.run reverts
    /// before it can record a stuck fee. The buy is rolled back with it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 2 ether);

        vm.expectRevert(bytes("owner is not the deployer"));
        e.run{value: 1 ether}();

        assertEq(address(this).balance, 2 ether, "the 1 ETH buy was returned");
        assertEq(address(e.factory()).balance, 0, "fee not stuck");
        assertEq(address(e.treasury()).balance, 0, "raise not booked");
        assertEq(address(e.daoOwner()).balance, 0, "owner balance");
        assertEq(e.daoOwner().received(), 0, "owner received");
        assertEq(e.ownerReceived(), 0, "counter rolled back");
        assertEq(e.factory().ownerOf(e.dao()), address(0), "creation rolled back");
        assertEq(e.stuck(), 0, "stuck counter");

        console2.log("patched factory balance");
        console2.log(address(e.factory()).balance);
        console2.log("patched treasury balance");
        console2.log(address(e.treasury()).balance);
        console2.log("patched owner received");
        console2.log(e.daoOwner().received());
    }

    /// An honest create-and-buy through the deployer pays the DAO owner 0.1 ETH
    /// and books 0.9 ETH at the treasury. A caller other than the deployer still reverts.
    function test_patched_ownerFeeReachesDaoOwner() public {
        DaoOwner owner = new DaoOwner();
        Treasury treasury = new Treasury();
        LZDeployer lz = new LZDeployer();
        Factory factory = new Factory(address(lz), address(treasury));
        address dao = address(0xDA0);

        vm.expectRevert(bytes("Caller not LZ Deployer"));
        factory.createCrossChainERC20DAO(dao, address(owner));

        lz.create(factory, dao, address(owner));
        assertEq(factory.ownerOf(dao), address(owner), "fee owner is the dao creator");
        assertEq(factory.realOwner(), address(owner), "creator recorded");
        assertTrue(factory.ownerOf(dao) != address(lz), "fee owner is not the deployer");

        vm.deal(address(this), 1 ether);
        factory.buy{value: 1 ether}(dao);

        assertEq(owner.received(), 0.1 ether, "owner fee");
        assertEq(address(owner).balance, 0.1 ether, "owner balance");
        assertEq(address(factory).balance, 0, "factory keeps nothing");
        assertEq(address(treasury).balance, 0.9 ether, "raise booked");
        assertEq(address(this).balance, 0, "buyer spent 1 ETH");

        console2.log("honest owner received");
        console2.log(owner.received());
        console2.log("honest treasury balance");
        console2.log(address(treasury).balance);
        console2.log("honest factory balance");
        console2.log(address(factory).balance);
    }
}
