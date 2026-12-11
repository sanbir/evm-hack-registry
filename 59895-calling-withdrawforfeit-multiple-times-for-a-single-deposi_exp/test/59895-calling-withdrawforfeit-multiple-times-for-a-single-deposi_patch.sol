// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vepoch.withdrawForfeit takes the
// forfeit out of the deposit's reward base (pending `earned` first, then `rewardTokensClaimed`
// by the amount paid back from the wallet), as the vEPOCH fix shipped on mainnet does.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi.sol";

// Patch verification for finding 59895 (repeated partial withdrawForfeit over-charges).
// The control (the over-payment happens on the original code) is the PoC's own test,
// test/59895-calling-withdrawforfeit-multiple-times-for-a-single-deposi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vepoch59895PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched Vepoch: the two partial forfeits (50% then 100%) cost 50 + 50,
    /// the same 100 as one full forfeit, so nothing is over-paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        Vepoch vepoch = e.vepoch();
        MiniToken rewardToken = e.rewardToken();

        assertEq(e.fairPaid(), 100e18, "single full forfeit reference");
        assertEq(e.totalPaidMultiStep(), 100e18, "two-step forfeit costs the same 100");
        assertEq(e.excess(), 0, "no over-payment");
        assertEq(e.marker().balanceOf(SINK), 0, "no harm marked at SINK");

        // The user paid back exactly the 100 it had claimed, not 150.
        assertEq(rewardToken.balanceOf(address(e)), 100e18, "user keeps 100 of its 200");
        assertEq(rewardToken.balanceOf(address(vepoch)), 100e18, "contract received 100");
        assertEq(vepoch.rewardTokensClaimed(1), 0, "reward base fully repaid");
        assertEq(vepoch.staked(1), 0, "deposit fully unlocked");
        console2.log("patched two-step forfeit total", e.totalPaidMultiStep());
    }

    /// Partial forfeits still work and add up to a single full forfeit, also when the
    /// deposit has pending rewards: those are used first, the wallet pays only the rest.
    function test_patched_partialForfeitsMatchFullForfeit() public {
        MiniToken rewardToken = new MiniToken("EPOCH-RWD");
        Vepoch vepoch = new Vepoch(rewardToken);
        rewardToken.mint(address(this), 300e18);
        rewardToken.approve(address(vepoch), type(uint256).max);

        // Deposit 1: one full forfeit. 40 pending + 60 claimed -> wallet pays 60.
        vepoch.seedDeposit(1, 100e18, 40e18, 60e18);
        vepoch.withdrawForfeit(1, 1e18);
        assertEq(rewardToken.balanceOf(address(vepoch)), 60e18, "full forfeit: wallet pays the claimed 60");
        assertEq(vepoch.earned(1), 0, "pending rewards forfeited");
        assertEq(vepoch.rewardTokensClaimed(1), 0, "claimed repaid");
        assertEq(vepoch.staked(1), 0, "deposit 1 unlocked");

        // Deposit 2: same state, forfeited 50% then the rest. Also 60 from the wallet.
        vepoch.seedDeposit(2, 100e18, 40e18, 60e18);
        vepoch.withdrawForfeit(2, 0.5e18); // forfeit 50: 40 pending + 10 from the wallet
        assertEq(vepoch.earned(2), 0, "step 1: pending used first");
        assertEq(vepoch.rewardTokensClaimed(2), 50e18, "step 1: 10 repaid");
        assertEq(vepoch.staked(2), 50e18, "step 1: half unlocked");
        vepoch.withdrawForfeit(2, 1e18); // forfeit 50: all from the wallet
        assertEq(vepoch.rewardTokensClaimed(2), 0, "step 2: claimed repaid");
        assertEq(vepoch.staked(2), 0, "deposit 2 unlocked");
        assertEq(rewardToken.balanceOf(address(vepoch)), 120e18, "two-step forfeit: wallet pays 60 again");

        // Deposit 3: pending rewards cover the first partial forfeit entirely.
        vepoch.seedDeposit(3, 100e18, 80e18, 20e18);
        vepoch.withdrawForfeit(3, 0.5e18); // forfeit 50 from the 80 pending
        assertEq(vepoch.earned(3), 30e18, "step 1: taken from pending");
        assertEq(vepoch.rewardTokensClaimed(3), 20e18, "step 1: claimed untouched");
        assertEq(rewardToken.balanceOf(address(vepoch)), 120e18, "step 1: nothing from the wallet");
        vepoch.withdrawForfeit(3, 1e18); // forfeit 50: 30 pending + 20 from the wallet
        assertEq(rewardToken.balanceOf(address(vepoch)), 140e18, "step 2: wallet pays the claimed 20");
        assertEq(vepoch.earned(3) + vepoch.rewardTokensClaimed(3), 0, "reward base used up");

        // Every deposit forfeited exactly its 100 reward base.
        assertEq(vepoch.totalForfeitPaid(), 300e18, "100 forfeited per deposit");
    }
}
