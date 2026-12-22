// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpinLottery._claimPrize no
// longer increments firstPrizeId when the first prize is drawn, as the Pashov Audit Group
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected.sol";

// Patch verification for finding 62544 (SpinLottery strands a prize when the first prizeId is drawn).
// The control (the window collapses 2 -> 0 on the original code) is the PoC's own test,
// test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected_exp.sol.
//
// Run offline: forge test --offline -vv
contract SpinLotteryFirstPrizePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant WINNER1 = 0x0000000000000000000000000000000000000a01;
    address internal constant WINNER2 = 0x0000000000000000000000000000000000000a02;

    uint8 internal constant RARITY = 1;
    uint88 internal constant TOKEN_A = 100;
    uint88 internal constant TOKEN_B = 200;

    /// Same run, patched lottery: drawing the first prize shrinks the window by one, so the
    /// exploit's check that it collapsed to 0 fails and nothing is marked as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("window must collapse 2 -> 0"));
        e.run();

        // The run was rolled back: no lottery deployed, no LOCKED-PRIZE marked.
        assertEq(e.lotteryAddr(), address(0), "run rolled back");
        assertEq(e.claimableAfterBuggy(), 0, "no result stored");

        // The same state the exploit builds, against the patched lottery.
        PrizeNFT nft = new PrizeNFT();
        SpinLottery lottery = new SpinLottery();
        nft.mint(address(lottery), TOKEN_A);
        nft.mint(address(lottery), TOKEN_B);
        lottery.seedPrize(RARITY, 1, address(nft), TOKEN_A);
        lottery.seedPrize(RARITY, 2, address(nft), TOKEN_B);
        lottery.setPointers(RARITY, 1, 3);
        assertEq(lottery.claimableCount(RARITY), 2, "two prizes seeded");

        // randomValue 0 draws index 0 = prizeId 1 = firstPrizeId, as in the exploit.
        lottery.spinAndClaim(RARITY, 0, WINNER1);
        (uint256 first, uint256 next) = lottery.getPointers(RARITY);
        assertEq(first, 1, "firstPrizeId stays at 1");
        assertEq(next, 2, "nextPrizeId drops to 2");
        assertEq(lottery.claimableCount(RARITY), 1, "window 2 -> 1: the survivor stays claimable");
        (, uint88 movedId,) = lottery.unpackPrize(lottery.getPrizeData(RARITY, 1));
        assertEq(movedId, TOKEN_B, "survivor moved into slot 1, inside the window");

        // The second spin delivers the survivor; nothing is left in the lottery.
        lottery.spinAndClaim(RARITY, 0, WINNER2);
        assertEq(nft.ownerOf(TOKEN_A), WINNER1, "first prize delivered");
        assertEq(nft.ownerOf(TOKEN_B), WINNER2, "survivor delivered, not stranded");
        assertEq(lottery.claimableCount(RARITY), 0, "pool drained");
        vm.expectRevert(SpinLottery.NoPrizesAvailable.selector);
        lottery.spinAndClaim(RARITY, 0, WINNER2);

        console2.log("patched claimable after first claim: 1, after second: 0");
    }

    /// The patched lottery still pays out every prize exactly once whatever index is drawn
    /// (first, middle, last), and reverts NoPrizesAvailable only once the pool is empty.
    function test_patched_drawsEveryPrizeOnce() public {
        PrizeNFT nft = new PrizeNFT();
        SpinLottery lottery = new SpinLottery();
        uint256 firstId = 5;
        uint256 n = 5;
        for (uint256 i = 0; i < n; i++) {
            uint88 id = uint88(1000 + i);
            nft.mint(address(lottery), id);
            lottery.seedPrize(RARITY, firstId + i, address(nft), id);
        }
        lottery.setPointers(RARITY, firstId, firstId + n);

        // Draws: middle (2), first (0), last (2 of 3), first (0), the only one left.
        uint256[5] memory draws = [uint256(2), 0, 2, 0, 7];
        for (uint256 k = 0; k < n; k++) {
            address winner = address(uint160(0xb00 + k));
            (address nftAddress, uint88 tokenId) = lottery.spinAndClaim(RARITY, draws[k], winner);
            assertEq(nftAddress, address(nft), "prize NFT contract");
            assertEq(nft.ownerOf(tokenId), winner, "prize delivered to the winner");
            assertEq(lottery.claimableCount(RARITY), n - k - 1, "window shrinks by exactly one per claim");
            (uint256 first,) = lottery.getPointers(RARITY);
            assertEq(first, firstId, "firstPrizeId never moves");
        }

        // Every NFT went out exactly once; none is left in the lottery.
        for (uint256 i = 0; i < n; i++) {
            address owner = nft.ownerOf(uint88(1000 + i));
            assertTrue(owner != address(lottery), "no prize stranded");
            assertTrue(owner != address(0), "every prize delivered");
        }
        vm.expectRevert(SpinLottery.NoPrizesAvailable.selector);
        lottery.spinAndClaim(RARITY, 0, WINNER1);
    }
}
