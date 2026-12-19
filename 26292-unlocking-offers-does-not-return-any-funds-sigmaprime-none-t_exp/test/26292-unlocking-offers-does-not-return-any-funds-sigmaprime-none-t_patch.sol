// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OfferLocker26292.unlockOffer
// copies offers[id].amount into amountToUnlock before delete, the change Term shipped
// in TermAuctionOfferLocker._unlock. Everything else is byte-for-byte the vulnerable
// file, including OfferLockerFixed26292 and the Exploit run.
import "../patch/src/test/26292-unlocking-offers-does-not-return-any-funds-sigmaprime-none-t.sol";

// Patch verification for finding 26292 (unlockOffer reads a storage pointer after delete).
// The control (the original locker pays 0 and keeps the 1000) is the PoC's own test,
// test/26292-unlocking-offers-does-not-return-any-funds-sigmaprime-none-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26292PatchTest is Test {
    /// Same run, patched locker: unlock returns the locked 1000, so the run's check
    /// that it paid 0 reverts and no deposit is left in a locker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("paid"));
        e.run();

        // The run was rolled back: it never committed a locker holding the deposit.
        assertEq(address(e.cash()), address(0), "no cash left");
        assertEq(address(e.locker()), address(0), "no locker left");
        assertEq(e.deposited(), 0, "deposit not committed");
        assertEq(e.paid(), 0, "paid not committed");
        assertEq(e.stuck(), 0, "nothing stuck");
        assertEq(e.got(), 0, "got not committed");

        // The same lock and unlock, without the run's require(paid == 0), returns the 1000.
        Cash26292 cash = new Cash26292();
        OfferLocker26292 locker = new OfferLocker26292(cash);
        cash.mint(address(locker), e.N());
        locker.lock(1, address(this), e.N());
        uint256 paid = locker.unlockOffer(1, address(this));
        assertEq(paid, e.N(), "returned the deposit");
        assertEq(locker.lastPaid(), e.N(), "touch saw the copy");
        assertEq(cash.balanceOf(address(locker)), 0, "locker empty");
        assertEq(cash.balanceOf(address(this)), e.N(), "offeror paid");
        (address who, uint256 amt) = locker.offers(1);
        assertEq(who, address(0), "offeror cleared");
        assertEq(amt, 0, "amount cleared");
        console2.log("patched paid");
        console2.log(paid);
    }

    /// An honest unlock pays the locked amount and nothing else. A missing offer
    /// pays 0, and unlocking the same id again does not move the tokens a second time.
    function test_patched_unlockReturnsLockedAmount() public {
        Cash26292 cash = new Cash26292();
        OfferLocker26292 locker = new OfferLocker26292(cash);

        cash.mint(address(locker), 7 ether);
        assertEq(locker.unlockOffer(9, address(this)), 0, "missing offer pays 0");
        assertEq(cash.balanceOf(address(locker)), 7 ether, "surplus stays");
        assertEq(cash.balanceOf(address(this)), 0, "caller got nothing");
        assertEq(locker.lastPaid(), 0, "touch saw 0");

        cash.mint(address(locker), 42 ether);
        locker.lock(3, address(this), 42 ether);
        assertEq(locker.recorded(), 42 ether, "lock records the amount");

        uint256 paid = locker.unlockOffer(3, address(this));
        assertEq(paid, 42 ether, "paid the locked amount");
        assertEq(locker.lastPaid(), 42 ether, "touch saw the copy");
        assertEq(cash.balanceOf(address(this)), 42 ether, "offeror received 42");
        assertEq(cash.balanceOf(address(locker)), 7 ether, "only the offer moved");
        (address who, uint256 amt) = locker.offers(3);
        assertEq(who, address(0), "offeror slot cleared");
        assertEq(amt, 0, "amount slot cleared");

        assertEq(locker.unlockOffer(3, address(this)), 0, "second unlock pays 0");
        assertEq(cash.balanceOf(address(this)), 42 ether, "second unlock moves nothing");
        assertEq(cash.balanceOf(address(locker)), 7 ether, "surplus still there");
        assertEq(locker.lastPaid(), 0, "second touch saw 0");
        console2.log("honest paid");
        console2.log(paid);
    }
}
