// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AccountingEngine.auctionSurplus
// compares surplusTransferPercentage to WAD and sells surplusAmount.wmul(WAD - pct), the
// change Open Dollar shipped in od-contracts PR 254 (commit 3e869ef). Everything else is
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.sol";

// Patch verification for finding 29347 (ONE_HUNDRED_WAD used where WAD is required).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_exp.sol.
//
// Run offline: forge test --offline -vv
contract SurplusAuctionHundredWadPatchTest is Test {
    uint256 constant SURPLUS = 3e18;

    /// Same attack, patched engine: 100% opens no auction, so amountToSell stays 0.
    /// The exploit's own `require(amountToSell == 297e18, ...)` reverts and rolls
    /// the 3e18 transfer back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SafeEngine safe = e.safeEngine();
        AccountingEngine acc = e.accountingEngine();
        SurplusAuctionHouse house = e.house();

        assertEq(safe.coinBalance(address(acc)), SURPLUS, "setup: engine holds 3e18");
        assertEq(safe.coinBalance(e.extraReceiver()), 0, "setup: receiver empty");
        assertEq(house.auctionCount(), 0, "setup: no auction");

        vm.expectRevert(abi.encodeWithSignature("Error(string)", "inflated amountToSell not demonstrated"));
        e.run();

        assertEq(house.auctionCount(), 0, "no ghost auction");
        assertEq(house.lastAmountToSell(), 0, "nothing recorded to sell");
        assertEq(acc.lastAuctionAmountToSell(), 0, "engine recorded no auction");
        assertEq(acc.lastTransferAmount(), 0, "transfer rolled back");
        assertEq(safe.coinBalance(e.extraReceiver()), 0, "receiver still empty");
        assertEq(safe.coinBalance(address(acc)), SURPLUS, "engine keeps the 3e18");
    }

    /// Honest 100% path, calling auctionSurplus directly: no auction, the whole
    /// 3e18 moves to the extra receiver.
    function test_patched_fullTransferSkipsAuction() public {
        (SafeEngine safe, SurplusAuctionHouse house, AccountingEngine acc, address receiver) = _engine(1e18);

        uint256 id = acc.auctionSurplus();

        assertEq(id, 0, "no auction id");
        assertEq(house.auctionCount(), 0, "no auction at 100%");
        assertEq(house.lastAmountToSell(), 0, "amountToSell not set");
        assertEq(acc.lastAuctionAmountToSell(), 0, "engine recorded no auction");
        assertEq(acc.lastTransferAmount(), SURPLUS, "full 3e18 transferred");
        assertEq(safe.coinBalance(receiver), SURPLUS, "receiver holds 3e18");
        assertEq(safe.coinBalance(address(acc)), 0, "engine spent the surplus");
    }

    /// Honest 50% path: the auction sells 1.5e18 and the other 1.5e18 is transferred.
    /// The old formula would have sold 3e18 * (100e18 - 0.5e18) / 1e18 = 298.5e18.
    function test_patched_halfSplitAuctionsTheRemainder() public {
        (SafeEngine safe, SurplusAuctionHouse house, AccountingEngine acc, address receiver) = _engine(0.5e18);

        uint256 id = acc.auctionSurplus();

        assertEq(id, 1, "one auction");
        assertEq(house.auctionCount(), 1, "auction created");
        assertEq(house.lastAmountToSell(), 1.5e18, "sells the 50% remainder");
        assertEq(acc.lastAuctionAmountToSell(), 1.5e18, "engine records 1.5e18");
        assertEq(acc.lastTransferAmount(), 1.5e18, "transfers the other 50%");
        assertEq(safe.coinBalance(receiver), 1.5e18, "receiver holds 1.5e18");
        // This reduction's auction house records the amount and does not pull coins.
        assertEq(safe.coinBalance(address(acc)), 1.5e18, "unsold half remains on the engine");
    }

    function _engine(uint256 pct)
        internal
        returns (SafeEngine safe, SurplusAuctionHouse house, AccountingEngine acc, address receiver)
    {
        receiver = address(0xE11A);
        safe = new SafeEngine();
        house = new SurplusAuctionHouse();
        acc = new AccountingEngine(safe, house, receiver, SURPLUS, 0, pct);
        safe.mintCoin(address(acc), SURPLUS);
    }
}
