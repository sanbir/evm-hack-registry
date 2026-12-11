// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ExternalBribe._supplyAt looks up
// the supply checkpoint at _nextEpochStart + DURATION - 1, the last second of the epoch being
// paid, as the Pashov recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul.sol";

// Patch verification for finding 58012 (ExternalBribe reads the next epoch's supply).
// The control (the voter is underpaid on the original code) is the PoC's own test,
// test/58012-h-01-incorrect-next-epoch-supply-usage-affects-reward-calcul_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58012PatchTest is Test {
    uint256 internal constant EPOCH_START = 1;
    uint256 internal constant POT = 1000 ether;

    /// Same run, patched bribe: the epoch is priced at its own supply of 100, so the voter is
    /// paid the full 1,000 and the exploit's check that it got the short 100 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken kitten = e.kitten();
        ExternalBribe bribe = e.bribe();

        vm.expectRevert(bytes("paid 100"));
        e.run();

        // The run was rolled back: nothing was paid short, nothing is stuck in the bribe.
        assertEq(e.paid(), 0, "no short payment recorded");
        assertEq(kitten.balanceOf(address(bribe)), 0, "no KITTEN stranded in the bribe");
        assertEq(kitten.balanceOf(address(e)), 0, "voter was not paid 100");

        // The same state the exploit builds: supply 100 during the epoch, 1,000 from the
        // exact start of the next one, voter holds 100, pot 1,000.
        bribe.writeSupply(EPOCH_START, 100);
        bribe.writeSupply(EPOCH_START + 7 days, 1000);
        bribe.setVoter(100, POT);
        kitten.mint(address(bribe), POT);

        assertEq(bribe.earned(EPOCH_START), POT, "earned uses the epoch's own supply");
        uint256 paid = bribe.getReward(EPOCH_START);
        assertEq(paid, POT, "voter is paid the whole 1000 pot");
        assertEq(kitten.balanceOf(address(this)), POT, "voter holds 1000");
        assertEq(kitten.balanceOf(address(bribe)), 0, "0 KITTEN left in the bribe (was 900)");
        console2.log("patched pay (wei)");
        console2.log(paid);
    }

    /// The patched lookup still picks the latest checkpoint INSIDE the epoch (including one
    /// written in its very last second), and the next epoch is priced at its own supply.
    function test_patched_supplyWithinEpochStillCounts() public {
        RewardToken kitten = new RewardToken();
        ExternalBribe bribe = new ExternalBribe(kitten);
        bribe.setVoter(100, POT);

        // Only a checkpoint at the epoch start: same result as before the fix.
        bribe.writeSupply(EPOCH_START, 100);
        assertEq(bribe.earned(EPOCH_START), POT, "single checkpoint: 100 * 1000 / 100");

        // A mid-epoch deposit raises the supply to 200: that is the epoch's supply.
        bribe.writeSupply(EPOCH_START + 3 days, 200);
        assertEq(bribe.earned(EPOCH_START), 500 ether, "mid-epoch checkpoint counts: 100 * 1000 / 200");

        // A checkpoint in the epoch's last second (DURATION - 1) still belongs to it.
        bribe.writeSupply(EPOCH_START + 7 days - 1, 400);
        assertEq(bribe.earned(EPOCH_START), 250 ether, "last-second checkpoint counts: 100 * 1000 / 400");

        // The next epoch's opening checkpoint is excluded from this epoch...
        bribe.writeSupply(EPOCH_START + 7 days, 1000);
        assertEq(bribe.earned(EPOCH_START), 250 ether, "boundary checkpoint excluded");

        // ...and is exactly what the next epoch is priced at.
        assertEq(bribe.earned(EPOCH_START + 7 days), 100 ether, "next epoch: 100 * 1000 / 1000");

        // Claiming pays the computed amount.
        kitten.mint(address(bribe), POT);
        uint256 paid = bribe.getReward(EPOCH_START);
        assertEq(paid, 250 ether, "paid");
        assertEq(kitten.balanceOf(address(this)), 250 ether, "voter balance");
        assertEq(kitten.balanceOf(address(bribe)), 750 ether, "rest stays for other voters");
    }
}
