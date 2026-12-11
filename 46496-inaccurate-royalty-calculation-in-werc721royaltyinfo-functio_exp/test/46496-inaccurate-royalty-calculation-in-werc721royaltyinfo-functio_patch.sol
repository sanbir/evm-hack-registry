// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): royalty percentages are basis
// points in both contracts. Bridge._getRoyaltyPercentage returns 100 (1%) as its default and
// WERC721.royaltyInfo divides by 10_000, the fix Sweep n' Flip shipped in
// snf-bridge-contracts-v1 PR 11 as Cantina's fix review describes it. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio.sol";

/// A collection that reports a 5% ERC-2981 royalty.
contract FivePercentRoyalty is IERC2981 {
    address public immutable creator;

    constructor(address creator_) {
        creator = creator_;
    }

    function royaltyInfo(uint256, uint256 salePrice) external view returns (address, uint256) {
        return (creator, salePrice * 5 / 100);
    }
}

// Patch verification for finding 46496 (WERC721.royaltyInfo pays 0.1% for the bridge's 1%).
// The control (the underpayment happens on the original code) is the PoC's own test,
// test/46496-inaccurate-royalty-calculation-in-werc721royaltyinfo-functio_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46496PatchTest is Test {
    address internal constant RECEIVER = 0x2222222222222222222222222222222222222222;
    address internal constant SELLER = 0x3333333333333333333333333333333333333333;

    /// Same run, patched contracts: the bridge's 1% is now 100 (basis points), not
    /// 0.001 ether. The exploit's check that it read the 0.001 ether unit fails, so the
    /// underpaying sale never happens. The same setup, carried out by hand on the patched
    /// contracts, pays the fair 1%.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 2 ether);

        vm.expectRevert(bytes("bridge 1% unit"));
        e.run{value: 1 ether}();

        // The run was rolled back: no sale at the 0.1% royalty took place.
        assertEq(e.paidRoyalty(), 0, "no royalty paid by the run");
        assertEq(RECEIVER.balance, 0, "receiver was not underpaid");
        assertEq(SELLER.balance, 0, "seller kept nothing of the royalty");
        assertEq(address(this).balance, 2 ether, "the 1 ETH came back with the revert");

        // The same steps the exploit takes, on the patched contracts: the bridge default
        // for a collection with no royalty, stored on the wrapper, then a 1 ETH sale.
        Bridge bridge = new Bridge();
        UndefinedRoyalty undefinedRoyalty = new UndefinedRoyalty();
        WERC721 nft = new WERC721();
        Sale sale = new Sale();

        uint256 onePercent = bridge._getRoyaltyPercentage(address(undefinedRoyalty));
        assertEq(onePercent, 100, "bridge 1% is 100 basis points");
        nft.setRoyalty(RECEIVER, onePercent, 0);

        uint256 paid = sale.buy{value: 1 ether}(nft, 1, payable(SELLER));
        assertEq(paid, 0.01 ether, "1 ETH sale pays the fair 1%");
        assertEq(RECEIVER.balance, 0.01 ether, "receiver got 0.01 ETH, not 0.001 ETH");
        assertEq(SELLER.balance, 0.99 ether, "seller got the rest");
        console2.log("patched royalty on a 1 ETH sale (wei)", paid);
    }

    /// The patched contracts still price every royalty source in one unit: a collection's own
    /// ERC-2981 rate, the bridge's default when the call reverts, and a wrapper fee on top.
    function test_patched_royaltyPercentagesAreBasisPoints() public {
        address creator = address(0xC0FFEE);
        Bridge bridge = new Bridge();

        // A collection that defines 5%: royaltyInfo(0, 10000) is 500, read as 500 basis points.
        FivePercentRoyalty collection = new FivePercentRoyalty(creator);
        uint256 defined = bridge._getRoyaltyPercentage(address(collection));
        assertEq(defined, 500, "5% is 500 basis points");

        // A contract without royaltyInfo: the call reverts and the default is 1% (100).
        Sale notAnNft = new Sale();
        assertEq(bridge._getRoyaltyPercentage(address(notAnNft)), 100, "catch branch default is 1%");

        // Wrapper with the collection's 5% and a 1% wrapper fee: 6% of the price.
        WERC721 nft = new WERC721();
        nft.setRoyalty(creator, defined, 100);
        (address receiver, uint256 amount) = nft.royaltyInfo(7, 2 ether);
        assertEq(receiver, creator, "receiver");
        assertEq(amount, 0.12 ether, "6% of 2 ETH");

        // The royalty a sale pays through the wrapper matches what the collection itself reports.
        nft.setRoyalty(creator, defined, 0);
        (, uint256 direct) = collection.royaltyInfo(7, 3 ether);
        (, uint256 wrapped) = nft.royaltyInfo(7, 3 ether);
        assertEq(wrapped, direct, "wrapper pays the collection's own 5%");
        assertEq(wrapped, 0.15 ether, "5% of 3 ETH");

        // End to end through Sale: 2 ETH at 5% pays the creator 0.1 ETH and the seller 1.9 ETH.
        Sale sale = new Sale();
        vm.deal(address(this), 2 ether);
        uint256 paid = sale.buy{value: 2 ether}(nft, 7, payable(SELLER));
        assertEq(paid, 0.1 ether, "royalty paid");
        assertEq(creator.balance, 0.1 ether, "creator got 5%");
        assertEq(SELLER.balance, 1.9 ether, "seller got the rest");
    }
}
