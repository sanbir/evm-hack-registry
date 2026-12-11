// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IPSeed keeps a per-token ETH
// reserve. mint adds the curve's buy price to the token's reserve and burn refuses to pay a
// sell quote larger than that reserve. Everything else is byte-for-byte the vulnerable file,
// including the Exploit, the curves and the attack it runs.
import "../patch/src/test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious.sol";

// Patch verification for finding 31586 (Pashov C-02: a caller-supplied IIPSeedCurve drains IPSeed).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31586-c-02-attacker-can-drain-all-eth-from-ipseed-due-to-malicious_exp.sol
// (test_exploit_malicious_curve_drains_pool).
//
// Run offline: forge test --offline -vv
contract Finding31586PatchTest is Test {
    uint256 constant DEPOSIT = 10 ether;

    /// Same Exploit, same run(): the evil token's burn now reverts, so the whole run is rolled
    /// back. The attacker gets nothing and the buyer keeps their 10 ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HonestBuyer buyer = e.buyer();
        IPSeed seed = e.ipSeed();
        vm.deal(address(buyer), DEPOSIT);

        vm.expectRevert(bytes("exceeds token reserve"));
        e.run();

        assertEq(address(e).balance, 0, "attacker received no ETH");
        assertEq(address(buyer).balance, DEPOSIT, "buyer keeps the 10 ETH");
        assertEq(address(seed).balance, 0, "nothing was taken from or left in IPSeed");
        assertFalse(e.victimExitOk(), "run was rolled back");
    }

    /// The same steps one at a time, so the honest deposit is really in the pool when the
    /// malicious curve quotes it: the free mint still works, but its sale is capped at the
    /// evil token's reserve (0), and the honest buyer can still sell for the full 10 ETH.
    function test_patched_maliciousCurveCannotSpendOtherDeposits() public {
        Exploit e = new Exploit();
        HonestBuyer buyer = e.buyer();
        IPSeed seed = e.ipSeed();
        MaliciousCurve evil = e.evilCurve();
        vm.deal(address(buyer), DEPOSIT);

        buyer.buy();
        assertEq(address(seed).balance, DEPOSIT, "pool holds the honest deposit");
        assertEq(seed.reserves(buyer.tokenId()), DEPOSIT, "lab token reserve is 10 ETH");

        uint256 evilId = seed.computeTokenId(address(this), "evil");
        seed.spawn(evilId, "Evil", "EVIL", "evil", evil, bytes32(0), address(this));
        seed.mint(evilId, 1);
        assertEq(seed.balanceOf(evilId, address(this)), 1, "free mint still succeeds");
        assertEq(seed.reserves(evilId), 0, "evil token brought in no ETH");

        (uint256 quoted,,,) = seed.getSellPrice(evilId, 1);
        assertEq(quoted, DEPOSIT, "the malicious curve still quotes the whole pool");
        uint256 attackerBefore = address(this).balance;
        vm.expectRevert(bytes("exceeds token reserve"));
        seed.burn(address(this), evilId, 1);
        assertEq(address(this).balance, attackerBefore, "attacker was paid nothing");
        assertEq(address(seed).balance, DEPOSIT, "pool still holds the 10 ETH");

        buyer.exit();
        assertEq(address(buyer).balance, DEPOSIT, "buyer sold back for the full 10 ETH");
        assertEq(seed.balanceOf(buyer.tokenId(), address(buyer)), 0, "buyer's token was burned");
        assertEq(seed.reserves(buyer.tokenId()), 0, "lab reserve spent on the honest sale");
        assertEq(address(seed).balance, 0, "pool is empty only after the honest exit");
    }

    /// Honest flow on the published curve: two holders of one token buy, then sell in turn.
    /// Each sale is paid from that token's reserve and the overpayment refund still works.
    function test_patched_honestBuyAndSellStillWork() public {
        HonestCurve curve = new HonestCurve();
        IPSeed seed = new IPSeed();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(alice, 30 ether);
        vm.deal(bob, 10 ether);

        uint256 id = seed.computeTokenId(alice, "lab-1");
        vm.prank(alice);
        seed.spawn(id, "Lab", "LAB", "lab-1", curve, bytes32(0), alice);

        vm.prank(alice);
        seed.mint{value: 25 ether}(id, 2); // pays 20 ETH, 5 ETH refunded
        vm.prank(bob);
        seed.mint{value: 10 ether}(id, 1);
        assertEq(alice.balance, 10 ether, "alice refunded the overpayment");
        assertEq(seed.reserves(id), 30 ether, "reserve = 3 tokens x 10 ETH");
        assertEq(address(seed).balance, 30 ether, "pool holds both deposits");

        vm.prank(bob);
        seed.burn(bob, id, 1);
        assertEq(bob.balance, 10 ether, "bob sold back for 10 ETH");
        vm.prank(alice);
        seed.burn(alice, id, 2);
        assertEq(alice.balance, 30 ether, "alice sold back for 20 ETH");
        assertEq(seed.reserves(id), 0, "reserve fully paid out");
        assertEq(seed.totalSupply(id), 0, "supply back to 0");
        assertEq(address(seed).balance, 0, "pool empty");
    }

    receive() external payable {}
}
