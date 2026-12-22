// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DEToken.transfer settles the
// sender's accrued interest, then takes the recipient's interest on the balance held before
// the transfer and moves the recipient's index to the pool index before the tokens arrive,
// as the Pashov recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los.sol";

// Patch verification for finding 66501 (Regnum DEToken interest on the post-transfer balance).
// The control (440 of interest on the original code) is the PoC's own test,
// test/66501-c-04-incorrect-detoken-interest-causes-pool-drainage-and-los_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66501PatchTest is Test {
    address internal constant ALICE = 0x2222222222222222222222222222222222222222;
    address internal constant BOB = 0x1111111111111111111111111111111111111111;
    address internal constant CAROL = 0x3333333333333333333333333333333333333333;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched DEToken: Bob's interest is 40 (on the 100 he held), so the
    /// exploit's check that it got 440 fails and no extra interest is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("440 interest"));
        e.run();

        // The run was rolled back: no token or marker was kept.
        assertEq(address(e.token()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker");

        // The same state the exploit builds, on the patched token.
        DEToken token = new DEToken();
        token.seed(ALICE, 1000 ether, 1.5 ether);
        token.seed(BOB, 100 ether, 1.1 ether);
        uint256 interest = token.transfer(ALICE, BOB, 1000 ether);
        assertEq(interest, 40 ether, "interest only on the 100 Bob held");
        assertEq(token.paid(), 40 ether, "paid 40, not 440");
        assertEq(token.deposits(BOB), 1100 ether, "the 1000 still moves");
        assertEq(token.deposits(ALICE), 0, "alice debited");
        assertEq(token.indexes(BOB), 1.5 ether, "bob now at the pool index");
        assertEq(token.senderInterest(), 0, "alice was already at the pool index");
        console2.log("patched interest (wei)");
        console2.log(interest);
    }

    /// Both sides are settled at the transfer: the sender keeps the interest she earned,
    /// the recipient earns only on what he held, and a transfer straight back pays nothing.
    function test_patched_transferSettlesBothSides() public {
        DEToken token = new DEToken();
        token.seed(ALICE, 1000 ether, 1.2 ether);
        token.seed(BOB, 100 ether, 1.1 ether);

        uint256 bobInterest = token.transfer(ALICE, BOB, 400 ether);
        assertEq(token.senderInterest(), 300 ether, "alice: 1000 * (1.5 - 1.2)");
        assertEq(bobInterest, 40 ether, "bob: 100 * (1.5 - 1.1)");
        assertEq(token.deposits(ALICE), 600 ether, "alice keeps 600");
        assertEq(token.deposits(BOB), 500 ether, "bob holds 500");
        assertEq(token.indexes(ALICE), 1.5 ether, "alice index moved");
        assertEq(token.indexes(BOB), 1.5 ether, "bob index moved");

        // Sending it back at the same pool index creates no interest on either side.
        uint256 back = token.transfer(BOB, ALICE, 500 ether);
        assertEq(back, 0, "no interest for alice");
        assertEq(token.senderInterest(), 0, "no interest for bob");
        assertEq(token.deposits(ALICE), 1100 ether, "alice holds 1100");
        assertEq(token.deposits(BOB), 0, "bob holds 0");
    }

    /// The chained-transfer drain from the finding: a fresh address whose index is old but
    /// whose balance is zero earns nothing when tokens are sent through it.
    function test_patched_chainedTransfersMintNothing() public {
        DEToken token = new DEToken();
        token.seed(ALICE, 1000 ether, 1.5 ether);
        token.seed(BOB, 0, 1.0 ether);
        token.seed(CAROL, 0, 1.0 ether);

        assertEq(token.transfer(ALICE, BOB, 1000 ether), 0, "hop 1 earns nothing");
        assertEq(token.transfer(BOB, CAROL, 1000 ether), 0, "hop 2 earns nothing");
        assertEq(token.senderInterest(), 0, "bob had no time at his old index with a balance");
        assertEq(token.deposits(CAROL), 1000 ether, "tokens arrive");
        assertEq(token.deposits(ALICE) + token.deposits(BOB) + token.deposits(CAROL), 1000 ether, "supply unchanged");
    }
}

