// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Ownable no longer
// writes the owner in a constructor, and initialize calls __Ownable_init(),
// the change Covalent shipped in PR 23. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/42307-h-01-usage-of-an-incorrect-version-of-ownbale-library-can-po.sol";

// Patch verification for finding 42307 (DelegatedStaking uses non-upgradeable Ownable).
// The control (takeOutRewardTokens reverts and 1000 CQT stays stuck) is the PoC's own
// test, test/42307-h-01-usage-of-an-incorrect-version-of-ownbale-library-can-po_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42307PatchTest is Test {
    /// Same run, patched staking: initialize writes the proxy owner, takeOut succeeds,
    /// then the PoC's check that the implementation still has a constructor owner reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("impl owner is deployer"));
        e.run();

        // run() rolled back: the proxy was never left holding the minted 1000 CQT.
        assertEq(e.cqt().balanceOf(address(e.proxy())), 0, "mint rolled back");
        assertEq(e.cqt().balanceOf(address(e)), 0, "deployer holds nothing after the revert");

        // The same initialize + takeOut the run attempted now releases the 1000 CQT.
        e.cqt().mint(address(e.proxy()), 1000 ether);
        IStaking staking = IStaking(address(e.proxy()));
        vm.startPrank(address(e));
        staking.initialize(uint128(1000 ether));
        assertEq(staking.owner(), address(e), "proxy owner is the deployer");
        assertEq(staking.rewardsLocked(), uint128(1000 ether), "rewards recorded");

        staking.takeOutRewardTokens(uint128(1000 ether));
        vm.stopPrank();
        assertEq(e.cqt().balanceOf(address(e)), 1000 ether, "owner received 1000 CQT");
        assertEq(e.cqt().balanceOf(address(e.proxy())), 0, "proxy emptied");
        assertEq(staking.rewardsLocked(), 0, "rewards unlocked");
    }

    /// An honest owner flow still works: initialize records the caller, takeOut pays
    /// that owner, and a non-owner is rejected.
    function test_patched_ownerCanTakeOutRewardTokens() public {
        Cqt cqt = new Cqt();
        DelegatedStaking impl = new DelegatedStaking(cqt);
        Proxy proxy = new Proxy(address(impl));
        cqt.mint(address(proxy), 1000 ether);

        IStaking staking = IStaking(address(proxy));
        staking.initialize(uint128(1000 ether));
        assertEq(staking.owner(), address(this), "proxy owner is the initializer");
        assertEq(impl.owner(), address(0), "implementation has no constructor owner");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        staking.takeOutRewardTokens(uint128(1000 ether));
        assertEq(cqt.balanceOf(address(proxy)), 1000 ether, "non-owner cannot withdraw");

        staking.takeOutRewardTokens(uint128(1000 ether));
        assertEq(cqt.balanceOf(address(this)), 1000 ether, "owner received 1000");
        assertEq(cqt.balanceOf(address(proxy)), 0, "proxy emptied");
        assertEq(staking.rewardsLocked(), 0, "locked rewards cleared");
    }
}
