// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched FlashLoanProvider: the callback target is the initiator, and a
// caller-chosen recipient is rejected. Zapper.leverDown is the owner entry
// that starts that loan. ZapperFixed in the same file is unchanged.
import {
    Coll,
    Exploit,
    FlashLoanProvider,
    Trove,
    Zapper
} from "../patch/src/test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we.sol";

// The control (the unsolicited loan extracts 60 COLL on the original code) is
// test/53948-h-02-the-flashloan-protection-for-zappers-is-insufficient-we_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding53948PatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);

    /// Same attack, patched provider: naming the zapper as recipient reverts,
    /// and the victim trove is untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.trove().collateral(VICTIM), 100, "setup: 100 collateral");
        assertEq(e.coll().balanceOf(address(this)), 0, "setup: attacker has no COLL");

        vm.expectRevert(bytes("Flash loan not properly initiated"));
        e.run();

        assertEq(e.trove().collateral(VICTIM), 100, "collateral stayed");
        assertEq(e.trove().debt(VICTIM), 40, "debt stayed");
        assertEq(e.coll().balanceOf(address(this)), 0, "attacker was paid nothing");
        assertEq(e.zapper().pulled(), 0, "callback did not take");
        assertEq(e.taken(), 0, "exploit recorded no equity");
    }

    /// The trove owner can still lever down through the zapper. A stranger cannot.
    function test_patched_ownerLeverDownPaysEquity() public {
        Coll coll = new Coll();
        Trove trove = new Trove(address(coll));
        Zapper zapper = new Zapper(address(new FlashLoanProvider()), address(trove));
        trove.open(VICTIM, 100, 40);

        vm.expectRevert(bytes("LZ: Caller not trove owner"));
        zapper.leverDown(VICTIM, address(this));
        assertEq(trove.collateral(VICTIM), 100, "stranger did not unwind");
        assertEq(coll.balanceOf(address(this)), 0, "stranger was paid nothing");

        vm.prank(VICTIM);
        zapper.leverDown(VICTIM, VICTIM);

        assertEq(trove.collateral(VICTIM), 0, "owner unwind cleared collateral");
        assertEq(trove.debt(VICTIM), 0, "owner unwind cleared debt");
        assertEq(coll.balanceOf(VICTIM), 60, "owner received 60 COLL");
        assertEq(zapper.pulled(), 60, "zapper recorded the take");
        assertEq(coll.balanceOf(address(this)), 0, "test contract received nothing");
    }
}
