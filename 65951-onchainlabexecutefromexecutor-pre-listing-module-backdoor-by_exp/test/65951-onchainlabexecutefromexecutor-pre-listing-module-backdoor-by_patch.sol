// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OnChainLab.installModule and
// OnChainLab.executeFromExecutor bump `state`, installModule records the NFT owner at install
// time, and executeFromExecutor reverts ExecutorOwnerMismatch once the owner has changed. This
// is the fix Molecule shipped in onchainlabs commit ee4592b2. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    Asset,
    OnChainLab,
    MaliciousExecutor
} from "../patch/src/test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by.sol";

// Patch verification for finding 65951 (pre-listing executor survives the Lab NFT sale).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65951-onchainlabexecutefromexecutor-pre-listing-module-backdoor-by_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65951PatchTest is Test {
    address constant BUYER = address(uint160(0xB00));

    /// Same attack, patched lab: the seller's executor call after the sale reverts, so the
    /// whole run unwinds and the seller ends with nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OnChainLab ocl = e.ocl();
        Asset asset = e.asset();

        vm.expectRevert(OnChainLab.ExecutorOwnerMismatch.selector);
        e.run();

        assertEq(asset.balanceOf(address(e)), 0, "seller got nothing");
        assertEq(ocl.executorInstalled(address(e.executor())), false, "run rolled back");
        assertEq(ocl.nftOwner(), address(e), "run rolled back: no sale recorded");
    }

    /// The same steps one by one (as the seller): the install moves `state`, so the buyer's
    /// snapshot shows the tampering, and the post-sale drain reverts and leaves the 5 ETH
    /// in the lab the buyer now owns.
    function test_patched_stateMovesAndBuyerKeepsAssets() public {
        Exploit e = new Exploit();
        OnChainLab ocl = e.ocl();
        Asset asset = e.asset();
        MaliciousExecutor executor = e.executor();
        uint256 listed = ocl.state();
        assertEq(listed, 5, "listing snapshot");

        asset.mint(address(ocl), 5 ether);
        vm.startPrank(address(e)); // the seller owns the lab
        ocl.installModule(ocl.MODULE_TYPE_EXECUTOR(), address(executor), bytes(""));
        assertEq(ocl.state(), listed + 1, "install bumps state: buyer sees the change");
        assertEq(ocl.ownerAtInstall(address(executor)), address(e), "executor bound to the seller");
        ocl.transferNft(BUYER);
        vm.stopPrank();

        vm.expectRevert(OnChainLab.ExecutorOwnerMismatch.selector);
        executor.sudoDoExec(ocl, address(e), 5 ether);

        assertEq(asset.balanceOf(address(ocl)), 5 ether, "buyer's lab keeps 5 ETH");
        assertEq(asset.balanceOf(address(e)), 0, "seller got nothing");
        assertEq(ocl.nftOwner(), BUYER, "buyer owns the lab");
    }

    /// Executors still work for the owner who installed them, and a new owner can install
    /// and use their own executor. Every call moves `state`.
    function test_patched_ownerExecutorStillWorks() public {
        Asset asset = new Asset();
        MaliciousExecutor executor = new MaliciousExecutor();
        OnChainLab ocl = new OnChainLab(asset, address(this));
        asset.mint(address(ocl), 5 ether);

        ocl.installModule(ocl.MODULE_TYPE_EXECUTOR(), address(executor), bytes(""));
        assertEq(ocl.state(), 6, "install bumps state");
        executor.sudoDoExec(ocl, address(0xA11CE), 2 ether);
        assertEq(asset.balanceOf(address(0xA11CE)), 2 ether, "owner's executor pays out");
        assertEq(ocl.state(), 7, "executor call bumps state");

        ocl.transferNft(BUYER);
        uint256 executorType = ocl.MODULE_TYPE_EXECUTOR();
        vm.prank(BUYER);
        ocl.installModule(executorType, address(executor), bytes(""));
        assertEq(ocl.ownerAtInstall(address(executor)), BUYER, "re-install binds to the buyer");
        executor.sudoDoExec(ocl, BUYER, 3 ether);
        assertEq(asset.balanceOf(BUYER), 3 ether, "buyer's own executor works");
        assertEq(asset.balanceOf(address(ocl)), 0, "lab paid out as instructed");
        assertEq(ocl.state(), 9, "every mutation moved state");
    }
}
