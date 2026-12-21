// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: RootsStaker gains claimBoostRewards, the H-06 claim interface.
// It calls BGTStaker.getReward and forwards the HONEY. RootsStakerFixed and
// Exploit.run() are unchanged. The control is the PoC's own test.
import {
    BGT,
    BGTStaker,
    Exploit,
    Honey,
    RootsStaker
} from "../patch/src/test/55116-h-06-bgt-stake-rewards-are-locked-pashov-audit-group-none-ro.sol";

// Patch verification for finding 55116 (BGT stake HONEY has no claim on Staker).
//
// Run offline: forge test --offline -vv
contract Finding55116PatchTest is Test {
    /// Same run(), patched Staker: the direct getReward still pays the user 0
    /// and the vault still holds 1000. claimBoostRewards then pulls that 1000
    /// out, so it is not locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.paidToUser(), 0, "direct claim still pays 0");
        assertEq(e.stuck(), 1000 ether, "1000 still in the vault after run");
        assertEq(e.honey().balanceOf(address(e.vault())), 1000 ether, "vault holds 1000");
        assertEq(e.honey().balanceOf(address(e.user())), 0, "user holds 0");
        assertEq(e.vault().earned(address(e.staker())), 1000 ether, "earned still on staker");
        assertEq(e.vault().staked(address(e.staker())), 1 ether, "stake recorded");

        uint256 paid = e.staker().claimBoostRewards(address(e.user()));

        assertEq(paid, 1000 ether, "claim pays 1000");
        assertEq(e.honey().balanceOf(address(e.vault())), 0, "vault emptied");
        assertEq(e.honey().balanceOf(address(e.user())), 1000 ether, "user received 1000");
        assertEq(e.vault().earned(address(e.staker())), 0, "earned cleared");
        assertEq(e.vault().staked(address(e.staker())), 1 ether, "stake unchanged");

        emit log_named_uint("patched direct claim", e.paidToUser());
        emit log_named_uint("patched claim paid", paid);
        emit log_named_uint("patched vault after claim", e.honey().balanceOf(address(e.vault())));
    }

    /// An honest boost still stakes the Staker, a direct getReward still pays
    /// only the caller, and claimBoostRewards forwards the booked HONEY once.
    function test_patched_claimBoostRewardsPaysHoney() public {
        Honey honey = new Honey();
        BGTStaker vault = new BGTStaker(honey);
        BGT bgt = new BGT(address(vault));
        RootsStaker staker = new RootsStaker(bgt);

        staker.queueBoost(1 ether, hex"01");
        staker.pokeBoost();
        assertEq(vault.staked(address(staker)), 1 ether, "boost staked the staker");

        uint256 n = 1000 ether;
        honey.mint(address(this), n);
        honey.approve(address(vault), n);
        vault.fundReward(address(staker), n);

        assertEq(vault.getReward(), 0, "caller is not the staked account");
        assertEq(honey.balanceOf(address(vault)), n, "still held before the claim");
        assertEq(vault.earned(address(staker)), n, "booked to the staker");

        address receiver = address(0xBEEF);
        uint256 paid = staker.claimBoostRewards(receiver);
        assertEq(paid, n, "pays N");
        assertEq(honey.balanceOf(receiver), n, "receiver got N");
        assertEq(honey.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.earned(address(staker)), 0, "earned cleared");

        assertEq(staker.claimBoostRewards(receiver), 0, "second claim is 0");
        assertEq(honey.balanceOf(receiver), n, "no second payout");
    }
}
