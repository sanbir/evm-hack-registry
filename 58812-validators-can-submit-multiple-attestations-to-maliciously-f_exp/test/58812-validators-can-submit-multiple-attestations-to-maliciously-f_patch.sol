// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DataMarket.submitBatchAttestation
// requires !attestationsReceived[batch][msg.sender] ("E40") and sets the flag before the vote
// is counted, the per-validator, per-epoch, per-batch guard Powerloom shipped for Quantstamp
// POW-2. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58812-validators-can-submit-multiple-attestations-to-maliciously-f.sol";

// Patch verification for finding 58812 (one validator attests twice and finalizes a batch).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58812-validators-can-submit-multiple-attestations-to-maliciously-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58812PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant MARKET = address(uint160(0xA11));
    string internal constant CID = "QmbWqxBEKC3P8tqsKc98xmWNzrzDtRLMiMPL8wBuTGsMnX";
    bytes32 internal constant MALICIOUS = keccak256("test-hash1");

    function _batch(uint256 epochId) internal pure returns (bytes32) {
        return keccak256(abi.encode(MARKET, CID, epochId));
    }

    /// Same attack, patched DataMarket: the validator's second attestation reverts with E40,
    /// so run() is rolled back and no settlement reaches the attacker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("E40"));
        e.run();
        assertEq(e.paid(), 0, "nothing paid");
        assertEq(address(e.market()), address(0), "run rolled back");

        // The same steps against a patched market we keep, to look at its state after the
        // rejected second vote: one vote, not finalized, the 100 token escrow intact.
        RewardToken reward = new RewardToken();
        DataMarket market = new DataMarket(reward);
        market.addValidator(address(this));
        market.submitBatchAttestation(MARKET, CID, 1, MALICIOUS);
        vm.expectRevert(bytes("E40"));
        market.submitBatchAttestation(MARKET, CID, 1, MALICIOUS);

        bytes32 batch = _batch(1);
        assertTrue(market.attestationsReceived(batch, address(this)), "first attestation recorded");
        assertEq(market.votes(batch, MALICIOUS), 1, "only one vote counted");
        assertFalse(market.finalized(batch), "batch stays open");
        assertEq(market.finalizedRoot(batch), bytes32(0), "no root finalized");
        assertEq(reward.balanceOf(address(this)), 0, "validator got nothing");
        assertEq(reward.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(reward.balanceOf(address(market)), 100 ether, "escrow intact");
        console2.log("votes for the malicious root after the rejected re-vote", market.votes(batch, MALICIOUS));
        console2.log("escrow left in DataMarket (wei)", reward.balanceOf(address(market)));
    }

    /// Honest consensus still works: two different validators attesting the same root reach
    /// the threshold, the batch is finalized and the settlement is paid once.
    function test_patched_twoValidatorsFinalize() public {
        address v1 = makeAddr("validator1");
        address v2 = makeAddr("validator2");
        RewardToken reward = new RewardToken();
        DataMarket market = new DataMarket(reward);
        market.addValidator(v1);
        market.addValidator(v2);
        bytes32 root = keccak256("honest-root");
        bytes32 batch = _batch(1);

        vm.prank(v1);
        market.submitBatchAttestation(MARKET, CID, 1, root);
        assertFalse(market.finalized(batch), "one vote is not enough");

        vm.prank(v2);
        market.submitBatchAttestation(MARKET, CID, 1, root);
        assertTrue(market.finalized(batch), "two validators finalize");
        assertEq(market.finalizedRoot(batch), root, "honest root");
        assertEq(market.votes(batch, root), 2, "two votes");
        assertEq(market.settlementTo(), v2, "settled to the attester that crossed the threshold");
        assertEq(reward.balanceOf(v2), 100 ether, "settlement paid");
        assertEq(reward.balanceOf(address(market)), 0, "escrow released once");

        // The guard is per batch: the same validator can attest the next epoch's batch.
        vm.prank(v1);
        market.submitBatchAttestation(MARKET, CID, 2, root);
        assertEq(market.votes(_batch(2), root), 1, "new batch, new vote");

        // A validator cannot switch to a different root in the same batch either.
        vm.prank(v1);
        vm.expectRevert(bytes("E40"));
        market.submitBatchAttestation(MARKET, CID, 2, keccak256("other-root"));
    }
}
