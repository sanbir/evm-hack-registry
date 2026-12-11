// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L1BlastBridge.initiateBridgeERC20
// encodes USDB as the L2 local token and DAI as the remote token, the order Blast shipped in
// L1BlastBridge._initiateBridgeERC20. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/29874-l1blastbridge-uses-wrong-token-order-when-bridging-usd-yield.sol";

// Patch verification for finding 29874 (L1BlastBridge uses the wrong token order when
// bridging the USD yield token). The control (the user is paid DAI on the original code) is
// the PoC's own test, test/29874-l1blastbridge-uses-wrong-token-order-when-bridging-usd-yield_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding29874PatchTest is Test {
    /// Same run, patched L1 bridge: L2 now transfers USDB, so the run's check that L2 paid
    /// DAI fails and the whole run is rolled back. The user is never paid DAI.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken dai = e.dai();
        MockToken usdb = e.usdb();
        L2BlastBridge l2 = e.l2();

        vm.expectRevert(bytes("L2 local token was not DAI"));
        e.run();

        // Rolled back: no DAI paid out, the L2 bridge keeps both balances.
        assertEq(dai.balanceOf(address(e)), 0, "user got no DAI");
        assertEq(e.receivedDai(), 0, "receivedDai not set");
        assertEq(dai.balanceOf(address(l2)), 1000 ether, "L2 keeps its DAI");
        assertEq(usdb.balanceOf(address(l2)), 1000 ether, "L2 keeps its USDB");

        // The same bridge call, made outside the run's assertions, pays USDB and no DAI.
        e.l1().initiateBridgeERC20(address(e), address(e), 1000 ether, bytes(""));
        assertEq(usdb.balanceOf(address(e)), 1000 ether, "user paid 1000 USDB");
        assertEq(dai.balanceOf(address(e)), 0, "user paid no DAI");
        assertEq(l2.paidLocal(), address(usdb), "L2 local token is USDB");
        assertEq(l2.paidRemote(), address(dai), "L2 remote token is DAI");
        assertEq(dai.balanceOf(address(l2)), 1000 ether, "DAI stays on L2");
        console.log("patched: user USDB", usdb.balanceOf(address(e)));
        console.log("patched: user DAI", dai.balanceOf(address(e)));
    }

    /// The patched bridge still works for honest users: a fresh deployment bridges any
    /// amount to the recipient in USDB, and the recorded local/remote pair is USDB/DAI.
    function test_patched_bridgePaysUsdbToRecipient() public {
        MockToken dai = new MockToken("Dai Stablecoin", "DAI");
        MockToken usdb = new MockToken("USDB", "USDB");
        CrossDomainMessenger messenger = new CrossDomainMessenger();
        L2BlastBridge l2 = new L2BlastBridge(dai, usdb);
        L1BlastBridge l1 = new L1BlastBridge(messenger, l2, dai, usdb);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        l1.initiateBridgeERC20(alice, bob, 250 ether, bytes("hi"));
        assertEq(usdb.balanceOf(bob), 250 ether, "bob paid 250 USDB");
        assertEq(dai.balanceOf(bob), 0, "bob paid no DAI");
        assertEq(l2.paidLocal(), address(usdb), "local USDB");
        assertEq(l2.paidRemote(), address(dai), "remote DAI");
        assertEq(l2.paidTo(), bob, "recipient");
        assertEq(l2.paidAmount(), 250 ether, "amount");

        l1.initiateBridgeERC20(alice, alice, 750 ether, bytes(""));
        assertEq(usdb.balanceOf(alice), 750 ether, "alice paid 750 USDB");
        assertEq(usdb.balanceOf(address(l2)), 0, "all USDB bridged out");
        assertEq(dai.balanceOf(address(l2)), 1000 ether, "L2 DAI untouched");
    }
}
