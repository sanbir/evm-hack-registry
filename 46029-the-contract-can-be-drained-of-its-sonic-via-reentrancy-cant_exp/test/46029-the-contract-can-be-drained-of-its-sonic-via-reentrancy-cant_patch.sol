// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Eggs.borrowMore is nonReentrant
// and stores Loans[msg.sender] before sendSonic, as the deployed EGGS contract does after the
// fix for Cantina's finding (commit 2f02fb77). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import {Eggs, Exploit} from "../patch/src/test/46029-the-contract-can-be-drained-of-its-sonic-via-reentrancy-cant.sol";

/// An honest borrower: accepts sonic and does nothing else.
contract HonestBorrower {
    Eggs public immutable eggs;

    constructor(Eggs e) {
        eggs = e;
    }

    function borrowMore(uint256 sonic) external {
        eggs.borrowMore(sonic);
    }

    receive() external payable {}
}

// Patch verification for finding 46029 (reentrancy in Eggs.borrowMore).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46029-the-contract-can-be-drained-of-its-sonic-via-reentrancy-cant_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46029PatchTest is Test {
    uint256 constant SLICE = 0.099 ether;

    receive() external payable {}

    /// Same attack, patched Eggs: the callback's second borrowMore hits the lock, the value
    /// call fails and the whole borrow is rolled back. The pool keeps all three slices.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Eggs eggs = e.eggs();
        vm.deal(address(this), 1 ether);
        eggs.fund{value: 0.297 ether}();

        vm.expectRevert(bytes("SONIC Transfer failed."));
        e.run();

        assertEq(address(eggs).balance, 0.297 ether, "pool keeps 0.297 sonic");
        assertEq(address(e).balance, 0, "exploit got nothing");
        assertEq(eggs.loans(address(e)), 0, "no loan booked");
        assertEq(eggs.totalBorrowed(), 0, "totalBorrowed unchanged");
        assertEq(e.rounds(), 0, "reentry rolled back");
    }

    /// The reentrant call itself is what the guard rejects: a direct nested borrowMore reverts
    /// with the guard's reason (seen here by calling from inside the value call).
    function test_patched_reentrantCallHitsGuard() public {
        Reenterer r = new Reenterer();
        Eggs eggs = r.eggs();
        vm.deal(address(this), 1 ether);
        eggs.fund{value: 0.297 ether}();

        r.go();

        assertEq(r.innerReason(), "ReentrancyGuard: reentrant call", "nested call rejected by the lock");
        assertEq(address(r).balance, SLICE, "only the outer slice was paid");
        assertEq(eggs.loans(address(r)), SLICE, "loan stored for the one slice");
        assertEq(address(eggs).balance, 0.198 ether, "two slices remain");
    }

    /// Honest flow still works: the loan is stored, totalBorrowed and the price check agree,
    /// and the lock is released so the same user can borrow again later.
    function test_patched_borrowMoreStoresLoanAndReleasesLock() public {
        Eggs eggs = new Eggs();
        HonestBorrower b = new HonestBorrower(eggs);
        eggs.openPosition(address(b), 0.1 ether);
        vm.deal(address(this), 1 ether);
        eggs.fund{value: 0.297 ether}();

        b.borrowMore(SLICE);
        assertEq(address(b).balance, SLICE, "borrower received one slice");
        assertEq(eggs.loans(address(b)), SLICE, "loan stored");
        assertEq(eggs.totalBorrowed(), SLICE, "totalBorrowed counts one slice");
        assertEq(address(eggs).balance, 0.198 ether, "pool pays one slice");
        assertEq(eggs.lastPrice(), 0.297 ether, "price unchanged: backing is cash + borrowed");

        // Lock released: a second, separate borrow goes through (this reduction books the
        // missing collateral instead of transferring eggs).
        b.borrowMore(SLICE);
        assertEq(eggs.loans(address(b)), 2 * SLICE, "second loan stored");
        assertEq(eggs.collateral(address(b)), 0.1 ether + SLICE, "excess was used up, collateral booked");
        assertEq(address(eggs).balance, SLICE, "pool pays the second slice");
    }
}

/// Re-enters borrowMore from the value call and records the nested revert reason instead of
/// bubbling it up, so the test can see which check stopped it.
contract Reenterer {
    Eggs public eggs;
    string public innerReason;
    bool private tried;

    constructor() {
        eggs = new Eggs();
        eggs.openPosition(address(this), 0.1 ether);
    }

    function go() external {
        eggs.borrowMore(0.099 ether);
    }

    receive() external payable {
        if (msg.sender == address(eggs) && !tried) {
            tried = true;
            try eggs.borrowMore(0.099 ether) {
                innerReason = "nested borrow succeeded";
            } catch Error(string memory reason) {
                innerReason = reason;
            }
        }
    }
}
