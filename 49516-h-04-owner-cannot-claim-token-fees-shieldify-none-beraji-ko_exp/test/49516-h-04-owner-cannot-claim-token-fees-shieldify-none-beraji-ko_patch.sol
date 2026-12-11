// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingKo.claimTokenFee caches
// lock.tokenFeeBalance in a local `fee` before clearing it and transfers `fee`, as the
// Shieldify H-04 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/49516-h-04-owner-cannot-claim-token-fees-shieldify-none-beraji-ko.sol";

// Patch verification for finding 49516 (StakingKo.claimTokenFee transfers the zeroed fee).
// The control (the owner is paid 0 on the original code) is the PoC's own test,
// test/49516-h-04-owner-cannot-claim-token-fees-shieldify-none-beraji-ko_exp.sol.
//
// Run offline: forge test --offline -vv
contract TokenFeeClaimPatchTest is Test {
    address internal constant OWNER = 0x0000000000000000000000000000000000000B0b;
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same run, patched StakingKo: the owner is paid the 1000 fee, so the exploit's check
    /// that it was paid 0 fails and the run reverts. Replaying the same steps as the
    /// owner shows the fee leaves the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        StakingKo staking = e.staking();

        vm.expectRevert(bytes("owner was paid"));
        e.run();

        // Rolled back: nothing accrued, nothing stuck.
        assertEq(token.balanceOf(address(staking)), 0, "nothing stuck");
        assertEq(token.balanceOf(address(e)), 2 * AMOUNT, "owner holds its 2000");

        // The same steps (accrue 1000, owner claims) on the patched contract pay the owner.
        vm.startPrank(address(e));
        token.approve(address(staking), AMOUNT);
        staking.accrue(AMOUNT);
        assertEq(token.balanceOf(address(staking)), AMOUNT, "fee accrued");
        uint256 before = token.balanceOf(address(e));
        staking.claimTokenFee(0);
        vm.stopPrank();

        uint256 paid = token.balanceOf(address(e)) - before;
        assertEq(paid, AMOUNT, "owner paid the 1000 fee");
        assertEq(token.balanceOf(address(staking)), 0, "no fee stuck in StakingKo");
        assertEq(staking.feeBalance(), 0, "fee balance cleared");
        (, uint256 claimed) = staking.mapPoolLocks(0, 0);
        assertEq(claimed, AMOUNT, "claimed books the 1000 that was paid");
        console2.log("patched owner payout", paid);
    }

    /// The patched claim still clears the balance (no double payout), pays later accruals,
    /// keeps tokenFeeClaimed equal to what was paid, and stays owner-only.
    function test_patched_claimPaysEachFeeOnce() public {
        MockToken token = new MockToken();
        StakingKo staking = new StakingKo(address(token), OWNER);
        token.mint(address(this), 2 * AMOUNT);
        token.approve(address(staking), 2 * AMOUNT);
        staking.accrue(AMOUNT);

        vm.expectRevert(bytes("only owner"));
        staking.claimTokenFee(0);

        vm.prank(OWNER);
        staking.claimTokenFee(0);
        assertEq(token.balanceOf(OWNER), AMOUNT, "first claim pays 1000");
        assertEq(staking.feeBalance(), 0, "balance cleared");

        vm.prank(OWNER);
        staking.claimTokenFee(0);
        assertEq(token.balanceOf(OWNER), AMOUNT, "second claim pays nothing more");

        staking.accrue(AMOUNT / 2);
        vm.prank(OWNER);
        staking.claimTokenFee(0);
        assertEq(token.balanceOf(OWNER), AMOUNT + AMOUNT / 2, "later accrual of 500 is paid");
        assertEq(token.balanceOf(address(staking)), 0, "every accrued fee left StakingKo");
        assertEq(token.balanceOf(address(this)), AMOUNT / 2, "the unaccrued 500 never left the payer");
        (uint256 bal, uint256 claimed) = staking.mapPoolLocks(0, 0);
        assertEq(bal, 0, "nothing left to claim");
        assertEq(claimed, AMOUNT + AMOUNT / 2, "claimed equals paid");
    }
}
