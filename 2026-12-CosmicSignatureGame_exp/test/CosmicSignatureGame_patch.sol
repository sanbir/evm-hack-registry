// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-CosmicSignatureGame.sol";
import {ArbPrecompileStub} from "./CosmicSignatureGame_exp.sol";

// Patch verification for the CosmicSignatureGame stale-deadline main-prize claim (Arbitrum One, 2026-12-17).
//
// The fix (patch/fix.diff): MainPrizeCommonV2._extendMainPrizeTime() adds the bid's time increment to
// Math.max(mainPrizeTime, block.timestamp) instead of to the stored mainPrizeTime. A bid placed after the
// deadline therefore sets a deadline one full increment in the future, and the new last bidder can no longer
// claim the main prize in the same transaction. This is the change the project committed for V4
// (PredictionExplorer/Cosmic-Signature 4fa55eb7), applied to the deployed V3 source. No storage or interface
// change. patch/runtime/<address>.hex is the patched source compiled with the on-chain implementation's exact
// settings (the original source reproduces the deployed bytecode); crypto-training's
// scripts/build-poc-patch.mjs builds it, and it is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-12-CosmicSignatureGame_exp --match-path test/CosmicSignatureGame_patch.sol -vv

interface IGame {
    function bidWithEth(int256 randomWalkNftId_, string calldata message_, uint256 bidCstRewardAmountMinLimit_)
        external
        payable;
    function claimMainPrize() external;
    function getNextEthBidPrice() external view returns (uint256);
    function getMainEthPrizeAmount() external view returns (uint256);
    function getMainPrizeTimeIncrement() external view returns (uint256);
    function mainPrizeTime() external view returns (uint256);
    function getDurationUntilMainPrize() external view returns (int256);
    function lastBidderAddress() external view returns (address);
    function roundNum() external view returns (uint256);
}

IGame constant GAME = IGame(0x6a714Ae7B5b6eA520F6BCA23d2E609C4Fd5863F2); // proxy
address constant GAME_IMPL = 0xc1b97E1b0baC86248653B18706dbC5c8898c5c06; // CosmicSignatureGameV3

// An honest player: bids, and claims only when the game lets it. No bid-and-claim in one call.
contract HonestBidder {
    function bid() external payable {
        GAME.bidWithEth{value: msg.value}(-1, "", 0);
    }

    function claim() external {
        GAME.claimMainPrize();
    }

    receive() external payable {}

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }
}

contract CosmicSignatureGamePatchTest is Test {
    error MainPrizeEarlyClaim(uint256 mainPrizeTime, uint256 blockTimeStamp);

    address payable constant ATTACKER = payable(0x1111111111111111111111111111111111111111); // Exploit's payee
    string constant PATCHED_RUNTIME = "patch/runtime/0xc1b97e1b0bac86248653b18706dbc5c8898c5c06.hex";

    function setUp() public {
        // Same fork and the same environment as test/CosmicSignatureGame_exp.sol (see the comments there):
        // the pinned block.number / basefee / blockhash and the ArbSys / ArbGasInfo stub only make the
        // incidental staker raffle inside claimMainPrize() deterministic; they touch no game state.
        vm.createSelectFork("http://127.0.0.1:8547", 534_012_454);
        vm.roll(26_646_803);
        vm.fee(7);
        vm.setBlockhash(26_646_802, bytes32(0));
        bytes memory stub = type(ArbPrecompileStub).runtimeCode;
        vm.etch(address(0x64), stub);
        vm.etch(address(0x6C), stub);
        vm.label(address(GAME), "CosmicSignatureGame");
        vm.label(GAME_IMPL, "CosmicSignatureGameV3");
    }

    function _applyPatch() internal {
        vm.etch(GAME_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // The Playground exploit (test/2026-12-CosmicSignatureGame.sol), unchanged: deployed by the attacker EOA
    // and funded with exactly one bid, as in the Playground.
    function _deployExploit() internal returns (Exploit exploit, uint256 bidPrice) {
        bidPrice = GAME.getNextEthBidPrice();
        vm.deal(ATTACKER, bidPrice);
        vm.prank(ATTACKER);
        exploit = new Exploit();
    }

    /// Control: on the original code one bid off the expired deadline leaves it expired, and the same
    /// transaction takes the main prize.
    function test_vulnerable_bidThenClaimTakesMainPrize() public {
        uint256 gameBefore = address(GAME).balance;
        int256 durationBefore = GAME.getDurationUntilMainPrize();
        (Exploit exploit, uint256 bidPrice) = _deployExploit();

        vm.prank(ATTACKER);
        exploit.run{value: bidPrice}();

        uint256 gain = ATTACKER.balance - bidPrice;
        emit log_named_int("vulnerable: seconds until the deadline before the bid", durationBefore);
        emit log_named_int("vulnerable: seconds until the deadline after the bid", exploit.durationAfterBid());
        emit log_named_decimal_uint("vulnerable: bid paid (ETH)", bidPrice, 18);
        emit log_named_decimal_uint("vulnerable: main prize taken (ETH)", exploit.mainPrizeTaken(), 18);
        emit log_named_decimal_uint("vulnerable: attacker net gain (ETH)", gain, 18);
        emit log_named_decimal_uint("vulnerable: game ETH before", gameBefore, 18);
        emit log_named_decimal_uint("vulnerable: game ETH after", address(GAME).balance, 18);

        assertLt(exploit.durationAfterBid(), int256(0), "vulnerable: the deadline is still in the past after the bid");
        assertEq(ATTACKER.balance, exploit.mainPrizeTaken(), "vulnerable: the attacker holds the whole main prize");
        assertGe(gain, 12 ether, "vulnerable: net gain of about 12.39 ETH");
        assertLt(address(GAME).balance, gameBefore, "vulnerable: the game lost ETH");
    }

    /// Patched code: the same exploit, same state. The bid now sets the deadline one increment after now,
    /// so claimMainPrize() reverts with MainPrizeEarlyClaim and the whole attack is rolled back.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 gameBefore = address(GAME).balance;
        uint256 mainPrizeTimeBefore = GAME.mainPrizeTime();
        address lastBidderBefore = GAME.lastBidderAddress();
        uint256 roundBefore = GAME.roundNum();
        uint256 increment = GAME.getMainPrizeTimeIncrement();
        (Exploit exploit, uint256 bidPrice) = _deployExploit();

        vm.expectRevert(
            abi.encodeWithSelector(MainPrizeEarlyClaim.selector, block.timestamp + increment, block.timestamp)
        );
        vm.prank(ATTACKER);
        exploit.run{value: bidPrice}();

        emit log_named_uint("patched: deadline the bid would have set, in seconds after now", increment);
        emit log_named_decimal_uint("patched: attacker ETH (the bid it started with)", ATTACKER.balance, 18);
        emit log_named_decimal_uint("patched: game ETH after", address(GAME).balance, 18);

        assertEq(ATTACKER.balance, bidPrice, "patched: the attacker gained nothing");
        assertEq(address(GAME).balance, gameBefore, "patched: the game keeps all its ETH");
        assertEq(GAME.lastBidderAddress(), lastBidderBefore, "patched: the honest last bidder is unchanged");
        assertEq(GAME.mainPrizeTime(), mainPrizeTimeBefore, "patched: the round state is unchanged");
        assertEq(GAME.roundNum(), roundBefore, "patched: the round was not ended");
    }

    /// Functionality on the patched code: a late bid restarts the round, and the last bidder is paid
    /// the main ETH prize once the new deadline is reached (and not before).
    function test_patched_lateBidThenOnTimeClaimPaysTheLastBidder() public {
        _applyPatch();
        uint256 increment = GAME.getMainPrizeTimeIncrement();
        uint256 roundBefore = GAME.roundNum();
        HonestBidder alice = new HonestBidder();

        // A bid placed after the deadline: the round continues with one full increment from now.
        assertLt(GAME.getDurationUntilMainPrize(), int256(0), "the deadline has passed");
        uint256 price = GAME.getNextEthBidPrice();
        vm.deal(address(this), price);
        alice.bid{value: price}();
        assertEq(GAME.lastBidderAddress(), address(alice), "alice is the last bidder");
        uint256 deadline = GAME.mainPrizeTime();
        assertEq(deadline, block.timestamp + increment, "late bid: deadline = now + one increment");

        // One second before the deadline the claim is still rejected.
        vm.warp(deadline - 1);
        vm.expectRevert(abi.encodeWithSelector(MainPrizeEarlyClaim.selector, deadline, deadline - 1));
        alice.claim();

        // At the deadline the last bidder claims and is paid the main ETH prize; the round ends.
        vm.warp(deadline);
        uint256 prize = GAME.getMainEthPrizeAmount();
        uint256 aliceBefore = address(alice).balance;
        alice.claim();
        emit log_named_uint("patched: seconds the honest last bidder waited after its bid", increment);
        emit log_named_decimal_uint("patched: main prize paid to the honest last bidder (ETH)", prize, 18);
        assertGt(prize, 0, "there is a main prize");
        assertEq(address(alice).balance - aliceBefore, prize, "the last bidder received the main prize");
        assertEq(GAME.roundNum(), roundBefore + 1, "the round ended and the next one began");
    }

    /// Functionality on the patched code: a bid placed while the round is live extends the deadline by
    /// exactly one increment, as it did before the fix.
    function test_patched_liveRoundBidExtendsDeadlineByOneIncrement() public {
        _applyPatch();
        uint256 increment = GAME.getMainPrizeTimeIncrement();
        HonestBidder alice = new HonestBidder();
        HonestBidder bob = new HonestBidder();

        uint256 price = GAME.getNextEthBidPrice();
        vm.deal(address(this), price);
        alice.bid{value: price}(); // late bid: the deadline is now one increment ahead

        vm.warp(block.timestamp + 600); // 600 seconds later the round is live
        uint256 deadlineBeforeBob = GAME.mainPrizeTime();
        assertGt(GAME.getDurationUntilMainPrize(), int256(0), "the round is live");
        price = GAME.getNextEthBidPrice();
        vm.deal(address(this), price);
        bob.bid{value: price}();

        emit log_named_uint("patched: live bid moved the deadline by (seconds)", GAME.mainPrizeTime() - deadlineBeforeBob);
        assertEq(GAME.lastBidderAddress(), address(bob), "bob is the last bidder");
        assertEq(GAME.mainPrizeTime(), deadlineBeforeBob + increment, "live bid: deadline += one increment");

        // Neither bidder can claim before the deadline.
        uint256 deadline = GAME.mainPrizeTime();
        vm.expectRevert(abi.encodeWithSelector(MainPrizeEarlyClaim.selector, deadline, block.timestamp));
        bob.claim();
    }
}
