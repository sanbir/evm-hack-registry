// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch test for the Aku-Auction (Akutar NFT) refund DoS + locked project funds.
// The patched AkuAuction (patch/src/AkuAuction.sol) credits refunds in processRefunds()
// instead of pushing ETH, lets each bidder pull theirs with withdrawRefund(), and gates
// claimProjectFunds() on refundProgress >= bidIndex (bidder index vs bidder index).
// patch/build-runtime.py compiles it with the deployed contract's settings and carries the
// immutables over; this test etches that runtime over the deployed AkuAuction.

interface IAkuAuction {
    function bid(uint8 amount) external payable;
    function processRefunds() external;
    function claimProjectFunds() external;
    function getPrice() external view returns (uint80);
    function refundProgress() external view returns (uint256);
    function bidIndex() external view returns (uint256);
    function totalBids() external view returns (uint256);
    function mintPassOwner(address) external view returns (uint256);
    function allBids(uint256) external view returns (address bidder, uint80 price, uint8 bidsPlaced, uint8 finalProcess);
    function akuNFTs() external view returns (address);
    // patched contract only
    function withdrawRefund() external;
    function pendingRefunds(address) external view returns (uint256);
    function totalPendingRefunds() external view returns (uint256);
}

// The PoC's malicious bidder: a contract that bids normally and reverts on every incoming ETH transfer
// (in test/AkutarNFT_exp.sol the test contract itself plays this role with the same fallback).
contract RevertingBidder {
    IAkuAuction internal immutable auction;

    constructor(IAkuAuction _auction) {
        auction = _auction;
    }

    function bid() external payable {
        auction.bid{value: msg.value}(1);
    }

    fallback() external {
        revert("CAUSE REVERT !!!");
    }
}

// Stand-in for the Akutar NFT contract (not set at the fork block): the airdrop is complete.
contract MockAkuNFT {
    function airdropProgress() external pure returns (uint256) {
        return type(uint256).max;
    }
}

contract AkutarNFTPatchTest is Test {
    IAkuAuction constant AKU = IAkuAuction(0xF42c318dbfBaab0EEE040279C6a2588Fa01a961d);
    address constant HONEST = 0xca2eB45533a6D5E2657382B0d6Ec01E33a425BF4;
    address constant OWNER = 0xCc0eCD808Ce4fEd81f0552b3889656B28aa2BAe9; // owner, also the `project` payee
    uint256 constant AUCTION_OVER = 1_650_674_809; // the PoC's warp target (after expiresAt)
    uint256 constant AKU_NFTS_SLOT = 12; // `akuNFT public akuNFTs` (Ownable._owner is slot 0)
    string constant PATCHED_RUNTIME = "patch/runtime/0xf42c318dbfbaab0eee040279c6a2588fa01a961d.hex";

    RevertingBidder attacker;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 14_636_844);
    }

    function _applyPatch() internal {
        vm.etch(address(AKU), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The PoC's sequence: the reverting contract bids 3.5 ETH, the honest user bids 3.75 ETH,
    // then time moves past the end of the auction.
    function _attack() internal {
        attacker = new RevertingBidder(AKU);
        vm.deal(address(this), 3.5 ether);
        attacker.bid{value: 3.5 ether}();
        vm.prank(HONEST);
        AKU.bid{value: 3.75 ether}(1);
        vm.warp(AUCTION_OVER);
    }

    // The refund processRefunds() owes bidder slot i (same formula as the contract).
    function _owed(uint256 i, uint256 finalPrice) internal view returns (address bidder, uint256 refund) {
        (address b, uint80 price, uint8 placed,) = AKU.allBids(i);
        bidder = b;
        refund = (uint256(price) - finalPrice) * placed;
        uint256 passes = AKU.mintPassOwner(b);
        if (passes > 0) refund += 0.5 ether * (placed < passes ? placed : passes);
    }

    // ---- control: the original code ------------------------------------------------------------

    function test_vulnerable_refundsBlocked() public {
        _attack();
        uint256 honestBefore = HONEST.balance;
        uint256 auctionBefore = address(AKU).balance;

        vm.expectRevert(bytes("Failed to refund bidder"));
        AKU.processRefunds();

        assertEq(AKU.refundProgress(), 1, "refund cursor never moves");
        assertEq(HONEST.balance, honestBefore, "honest bidder gets no refund");
        assertEq(address(AKU).balance, auctionBefore, "every refund stays in the auction");
        emit log_named_decimal_uint("honest bidder refund blocked, auction keeps (ETH)", address(AKU).balance, 18);
    }

    function test_vulnerable_projectFundsLocked() public {
        // No attacker: refunds complete, yet the owner's sweep is still impossible.
        vm.prank(HONEST);
        AKU.bid{value: 3.75 ether}(1);
        vm.warp(AUCTION_OVER);
        AKU.processRefunds();
        assertEq(AKU.refundProgress(), AKU.bidIndex(), "all refunds processed");
        assertGt(AKU.totalBids(), AKU.bidIndex(), "NFT count exceeds bidder index");

        address nft = address(new MockAkuNFT());
        vm.store(address(AKU), bytes32(AKU_NFTS_SLOT), bytes32(uint256(uint160(nft))));
        vm.prank(OWNER);
        vm.expectRevert(bytes("Refunds not yet processed"));
        AKU.claimProjectFunds();
        emit log_named_uint("refundProgress", AKU.refundProgress());
        emit log_named_uint("totalBids", AKU.totalBids());
    }

    // ---- the patched code ----------------------------------------------------------------------

    function test_patched_exploitBlocked() public {
        _applyPatch();
        _attack();
        uint256 honestBefore = HONEST.balance;

        AKU.processRefunds(); // the reverting bidder no longer matters: nothing is pushed

        uint256 bidIdx = AKU.bidIndex();
        assertEq(AKU.refundProgress(), bidIdx, "every bidder slot processed");
        uint256 finalPrice = AKU.getPrice();
        uint256 sum;
        for (uint256 i = 1; i < bidIdx; i++) {
            (address bidder, uint256 refund) = _owed(i, finalPrice);
            assertEq(AKU.pendingRefunds(bidder), refund, "refund recorded for every bidder");
            sum += refund;
        }
        assertEq(AKU.totalPendingRefunds(), sum);
        assertEq(AKU.pendingRefunds(address(attacker)), 2.1 ether, "attacker's own refund is only credited");

        uint256 honestRefund = AKU.pendingRefunds(HONEST);
        assertEq(honestRefund, 4.2 ether);
        vm.prank(HONEST);
        AKU.withdrawRefund();
        assertEq(HONEST.balance, honestBefore + 4.2 ether, "honest bidder gets the refund");
        emit log_named_decimal_uint("honest bidder refund received (ETH)", HONEST.balance - honestBefore, 18);
        emit log_named_decimal_uint("total refunds credited (ETH)", sum, 18);
    }

    function test_patched_projectCanClaimAfterRefunds() public {
        _applyPatch();
        _attack();
        AKU.processRefunds();
        assertGt(AKU.totalBids(), AKU.bidIndex(), "NFT count still exceeds bidder index");

        address nft = address(new MockAkuNFT());
        vm.store(address(AKU), bytes32(AKU_NFTS_SLOT), bytes32(uint256(uint160(nft))));
        assertEq(AKU.akuNFTs(), nft);

        uint256 owed = AKU.totalPendingRefunds();
        uint256 auctionBefore = address(AKU).balance;
        uint256 projectBefore = OWNER.balance;
        vm.prank(OWNER);
        AKU.claimProjectFunds();
        assertEq(OWNER.balance - projectBefore, auctionBefore - owed, "project receives the proceeds");
        assertEq(address(AKU).balance, owed, "bidders' refunds stay in the contract");

        // Refunds remain withdrawable after the sweep, exactly once.
        uint256 honestBefore = HONEST.balance;
        vm.startPrank(HONEST);
        AKU.withdrawRefund();
        vm.expectRevert(bytes("No refund"));
        AKU.withdrawRefund();
        vm.stopPrank();
        assertEq(HONEST.balance - honestBefore, 4.2 ether);
        emit log_named_decimal_uint("project claimed (ETH)", auctionBefore - owed, 18);
        emit log_named_decimal_uint("refunds left for bidders (ETH)", owed, 18);
    }
}
