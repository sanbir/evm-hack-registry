// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CErc721.transfer forces a
// claim for the sender and the receiver before the balance moves, so both accounts'
// interestIndex is the current supplyIndex. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    CErc721,
    Claimer,
    Exploit,
    RewardToken
} from "../patch/src/test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m.sol";

// Patch verification for finding 62379 (Fungify FNG-11, interest claimed twice after a
// cToken transfer). The control (the attack succeeds on the original code) is the PoC's
// own test, test/62379-fng-11-all-interest-tokens-can-be-stolen-from-the-interest-m_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62379PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant SUPPLY_INDEX_SLOT = 1; // CErc721.supplyIndex

    /// Same attack, patched CErc721: the transfer sets the receiver's index to 2e18, so
    /// the Exploit's own check that the receiver kept the stale index fails and run()
    /// reverts. Replaying the same call sequence step by step shows what the patched
    /// market pays: 100 for the 100 ether that was held, nothing for the transferred copy.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("stale index"));
        e.run();
        assertEq(address(e.market()), address(0), "run() rolled back");

        // The same calls as Exploit.run(), from this contract.
        RewardToken reward = new RewardToken();
        CErc721 market = new CErc721(reward);
        Claimer claimer = new Claimer();
        reward.mint(address(market), 200 ether);
        market.mint(address(this), 100 ether);
        market.poke(address(this));
        claimer.poke(market);
        market.accrue();
        market.claim(address(this));
        reward.transfer(ATTACKER, reward.balanceOf(address(this)));
        market.transfer(address(claimer), 100 ether);
        claimer.take(market, ATTACKER);
        market.note();

        assertEq(market.receiverIndexAfter(), 2e18, "receiver index synced on transfer");
        assertEq(market.drained(), 100 ether, "interest paid once");
        assertEq(reward.balanceOf(ATTACKER), 100 ether, "attacker only gets what the position earned");
        assertEq(reward.balanceOf(address(market)), 100 ether, "second 100 stays in the market");
    }

    /// Honest holders still earn: a holder who transfers without claiming first is paid
    /// its accrued interest by the transfer, and the receiver earns only from the moment
    /// it received the tokens.
    function test_patched_transferSettlesInterestForBothSides() public {
        RewardToken reward = new RewardToken();
        CErc721 market = new CErc721(reward);
        Claimer receiver = new Claimer();
        reward.mint(address(market), 1000 ether);

        market.mint(address(this), 100 ether);
        market.poke(address(this));
        receiver.poke(market);
        market.accrue(); // supplyIndex 1e18 -> 2e18

        // No claim before the transfer: the forced claim pays the sender its 100.
        market.transfer(address(receiver), 100 ether);
        assertEq(reward.balanceOf(address(this)), 100 ether, "sender paid its accrued interest");
        assertEq(market.supplyInterestStoredInternal(address(receiver)), 0, "receiver starts at zero");
        (uint256 receiverIndex,) = market.supplyInterest(address(receiver));
        assertEq(receiverIndex, 2e18, "receiver index is the current supplyIndex");

        // The index grows by half while the receiver holds the tokens: it earns 50.
        vm.store(address(market), bytes32(SUPPLY_INDEX_SLOT), bytes32(uint256(3e18)));
        assertEq(market.supplyIndex(), 3e18, "slot check");
        assertEq(market.supplyInterestStoredInternal(address(receiver)), 50 ether, "receiver accrues from 2e18");
        receiver.take(market, address(0xBEEF));
        assertEq(reward.balanceOf(address(0xBEEF)), 50 ether, "receiver paid for its holding period");
        assertEq(market.paidOut(), 150 ether, "total paid = 100 + 50");
        assertEq(reward.balanceOf(address(market)), 850 ether, "market keeps the rest");
        assertEq(market.accountTokens(address(receiver)), 100 ether, "balance moved");
        assertEq(market.accountTokens(address(this)), 0, "sender emptied");
    }
}
