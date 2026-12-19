// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): `_checkpoint_lender`
// and `_checkpoint_market` advance the epoch tracker only when the fill moves
// it forward, the bodies OpenCoreCH shipped in the veRWA contest snapshot.
// Everything else is the vulnerable file, including Exploit.run().
import "../patch/src/test/26975-h-07-lack-of-access-control-in-lendingledgersolcheckpoint-le.sol";

// Patch verification for finding 26975 (H-07). The control — checkpoint_lender(..., 0)
// zeros the reward on the original code — is the PoC's own test,
// test/26975-h-07-lack-of-access-control-in-lendingledgersolcheckpoint-le_exp.sol.
//
// Run offline: forge test --offline -vv
contract LendingLedgerCheckpointPatchTest is Test {
    uint256 internal constant WEEK = 7 days;
    uint256 internal constant DEPOSIT = 10 ether;

    /// Same Exploit.run(), patched ledger: the grief call no longer zeros M2,
    /// so the run's `require(griefedReward == 0)` reverts and both claims roll back.
    function test_patched_exploitBlocked() public {
        vm.warp(1706075008);

        Exploit e = new Exploit();
        LendingLedger ledger = e.ledger();
        address victim = address(e.victim());
        address m1 = e.M1();
        address m2 = e.M2();
        uint256 e0 = e.depositEpoch();
        uint256 e1 = e.rewardEpoch();

        _plantDeposit(ledger, m1, victim, e0, DEPOSIT, DEPOSIT);
        _plantDeposit(ledger, m2, victim, e0, DEPOSIT, 2 * DEPOSIT);
        vm.deal(address(ledger), 20 ether);

        vm.expectRevert(bytes("expected griefed claim to be 0"));
        e.run();

        // The run rolled back: the victim was paid nothing, the ledger kept the 20 ETH.
        assertEq(victim.balance, 0, "victim paid nothing");
        assertEq(address(ledger).balance, 20 ether, "ledger kept its balance");
        assertEq(ledger.lendingMarketBalancesEpoch(m2, victim), e0, "grief did not stick");

        // The same grief call, then a real claim: M2 pays 3 ETH (10 of 20), M1 pays 6 ETH.
        e.griefer().grief(ledger, m2, victim);
        assertEq(ledger.lendingMarketBalancesEpoch(m2, victim), e0, "epoch not moved to 0");
        uint256 griefed = e.victim().claimFrom(ledger, m2, e1, e1);
        uint256 control = e.victim().claimFrom(ledger, m1, e1, e1);
        assertEq(griefed, 3 ether, "M2 pays half of 6 ETH");
        assertEq(control, 6 ether, "M1 still pays the full reward");
        assertEq(victim.balance, 9 ether, "3 + 6");
        assertEq(address(ledger).balance, 11 ether, "20 - 9");
        console2.log("patched griefed reward (M2)");
        console2.log(griefed);
        console2.log("patched control reward (M1)");
        console2.log(control);
    }

    /// A deposit, a zero-limit checkpoint from a third party, then an honest
    /// forward checkpoint and claim. The zero limit does not move the epoch;
    /// the forward checkpoint fills the gap and claim pays 6 ETH.
    function test_patched_honestCheckpointAndClaim() public {
        vm.warp(1706075008);
        MockGaugeController mgc = new MockGaugeController();
        LendingLedger ledger = new LendingLedger(address(mgc), address(this));
        vm.deal(address(ledger), 20 ether);

        address market = makeAddr("market");
        address lender = makeAddr("lender");
        address anyone = makeAddr("anyone");
        ledger.whiteListLendingMarket(market, true);

        uint256 depositEpoch = (block.timestamp / WEEK) * WEEK;
        uint256 fromEpoch = depositEpoch + 5 * WEEK;
        uint256 toEpoch = fromEpoch + 5 * WEEK;
        ledger.setRewards(fromEpoch, toEpoch, uint248(1 ether));

        vm.prank(market);
        ledger.sync_ledger(lender, int256(DEPOSIT));
        assertEq(ledger.lendingMarketBalancesEpoch(market, lender), depositEpoch, "first deposit epoch");
        assertEq(ledger.lendingMarketTotalBalanceEpoch(market), depositEpoch, "first market epoch");
        assertEq(ledger.lendingMarketBalances(market, lender, depositEpoch), DEPOSIT, "balance at deposit");
        assertEq(ledger.userClaimedEpoch(market, lender), depositEpoch, "claim cursor");

        vm.warp(block.timestamp + 20 weeks);
        uint256 currEpoch = (block.timestamp / WEEK) * WEEK;

        vm.startPrank(anyone);
        ledger.checkpoint_lender(market, lender, 0);
        ledger.checkpoint_market(market, 0);
        vm.stopPrank();
        assertEq(ledger.lendingMarketBalancesEpoch(market, lender), depositEpoch, "lender epoch not decreased");
        assertEq(ledger.lendingMarketTotalBalanceEpoch(market), depositEpoch, "market epoch not decreased");
        assertEq(ledger.lendingMarketBalances(market, lender, fromEpoch), 0, "gap not filled by a past limit");

        ledger.checkpoint_lender(market, lender, type(uint256).max);
        ledger.checkpoint_market(market, type(uint256).max);
        assertEq(ledger.lendingMarketBalancesEpoch(market, lender), currEpoch, "lender epoch advanced");
        assertEq(ledger.lendingMarketTotalBalanceEpoch(market), currEpoch, "market epoch advanced");
        assertEq(ledger.lendingMarketBalances(market, lender, fromEpoch), DEPOSIT, "gap filled forward");
        assertEq(ledger.lendingMarketTotalBalance(market, fromEpoch), DEPOSIT, "market gap filled");

        vm.prank(lender);
        ledger.claim(market, fromEpoch, toEpoch);
        assertEq(lender.balance, 6 ether, "6 epochs at 1 ETH, sole depositor");
        console2.log("honest claim");
        console2.log(lender.balance);
    }

    function _plantDeposit(
        LendingLedger ledger,
        address market,
        address lender,
        uint256 epoch,
        uint256 deposit,
        uint256 totalBalance
    ) internal {
        vm.store(address(ledger), _lendingMarketBalancesSlot(market, lender, epoch), bytes32(deposit));
        vm.store(address(ledger), _lendingMarketBalancesEpochSlot(market, lender), bytes32(epoch));
        vm.store(address(ledger), _lendingMarketTotalBalanceSlot(market, epoch), bytes32(totalBalance));
        vm.store(address(ledger), _lendingMarketTotalBalanceEpochSlot(market), bytes32(epoch));
        vm.store(address(ledger), _userClaimedEpochSlot(market, lender), bytes32(epoch));
    }

    function _lendingMarketBalancesSlot(address market, address lender, uint256 epoch) internal pure returns (bytes32) {
        bytes32 inner1 = keccak256(abi.encode(market, uint256(3)));
        bytes32 inner2 = keccak256(abi.encode(lender, inner1));
        return keccak256(abi.encode(epoch, inner2));
    }

    function _lendingMarketBalancesEpochSlot(address market, address lender) internal pure returns (bytes32) {
        bytes32 inner = keccak256(abi.encode(market, uint256(4)));
        return keccak256(abi.encode(lender, inner));
    }

    function _lendingMarketTotalBalanceSlot(address market, uint256 epoch) internal pure returns (bytes32) {
        bytes32 inner = keccak256(abi.encode(market, uint256(5)));
        return keccak256(abi.encode(epoch, inner));
    }

    function _lendingMarketTotalBalanceEpochSlot(address market) internal pure returns (bytes32) {
        return keccak256(abi.encode(market, uint256(6)));
    }

    function _userClaimedEpochSlot(address market, address lender) internal pure returns (bytes32) {
        bytes32 inner = keccak256(abi.encode(market, uint256(7)));
        return keccak256(abi.encode(lender, inner));
    }
}
