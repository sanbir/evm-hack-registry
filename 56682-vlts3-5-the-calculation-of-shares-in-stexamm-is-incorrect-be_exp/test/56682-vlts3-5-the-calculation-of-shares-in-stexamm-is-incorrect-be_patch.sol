// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AMM.deposit prices
// shares with amountToken1PendingLPWithdrawal(), which subtracts surplus native
// token1 from the stored pending amount. Everything else is byte-for-byte the
// vulnerable file, including AMMFixed, ShareMarker, and Exploit.
import "../patch/src/test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be.sol";

// Patch verification for finding 56682 (STEXAMM deposit uses a stale pending LP withdrawal).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56682-vlts3-5-the-calculation-of-shares-in-stexamm-is-incorrect-be_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56682PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched AMM: the live pending LP is 6, so the deposit mints 18
    /// and the exploit's check for 27 shares reverts. The run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("27 shares"));
        e.run();

        // CREATE inside run() is unwound: the exploit never kept an AMM or marker.
        assertEq(address(e.amm()), address(0), "amm deploy rolled back");
        assertEq(address(e.marker()), address(0), "marker deploy rolled back");

        // Same stored state the exploit builds (pendingLP still 12) now mints 18.
        AMM amm = new AMM();
        ShareMarker marker = new ShareMarker();
        assertEq(amm.pendingLP(), 12 ether, "stored pending still 12");
        assertEq(amm.excessNative(), 6 ether, "surplus native 6");
        assertEq(amm.amountToken1PendingLPWithdrawal(), 6 ether, "live pending 6");
        uint256 minted = amm.deposit(address(this), 18 ether);
        assertEq(minted, 18 ether, "18 shares");
        assertEq(amm.sharesOf(address(this)), 18 ether, "credited 18");
        assertEq(amm.lastPending1(), 6 ether, "formula used live pending");
        assertEq(amm.lastTotal(), 18 ether, "denominator 18");
        assertEq(amm.pendingLP(), 12 ether, "stored pending unchanged");
        assertEq(marker.balanceOf(SINK), 0, "sink not credited");
        console2.log("patched mint");
        console2.log(minted);
        console2.log("live pending");
        console2.log(amm.lastPending1());
        console2.log("total assets");
        console2.log(amm.lastTotal());
    }

    /// An honest depositor still gets a 1:1 mint, and a second deposit prices
    /// against the updated reserves with the same live pending LP of 6.
    function test_patched_depositMintsFairShares() public {
        AMM amm = new AMM();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        uint256 first = amm.deposit(alice, 18 ether);
        assertEq(first, 18 ether, "alice 18");
        assertEq(amm.sharesOf(alice), 18 ether, "alice credited");
        assertEq(amm.supply(), 36 ether, "supply after first");
        assertEq(amm.reserve1(), 36 ether, "reserve after first");
        assertEq(amm.lastTotal(), 18 ether, "first denominator");

        uint256 second = amm.deposit(bob, 18 ether);
        assertEq(second, 18 ether, "bob 18");
        assertEq(amm.sharesOf(bob), 18 ether, "bob credited");
        assertEq(amm.supply(), 54 ether, "supply after second");
        assertEq(amm.reserve1(), 54 ether, "reserve after second");
        assertEq(amm.lastPending1(), 6 ether, "live pending still 6");
        assertEq(amm.lastTotal(), 36 ether, "second denominator 36+6-6");
        assertEq(amm.amountToken1PendingLPWithdrawal(), 6 ether, "getter still 6");
    }
}
