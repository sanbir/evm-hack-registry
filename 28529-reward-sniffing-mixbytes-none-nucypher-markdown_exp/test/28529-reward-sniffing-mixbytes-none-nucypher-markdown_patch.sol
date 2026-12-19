// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: withdrawAll reverts unless escrow.getAllTokens(pool) is 0,
// the check NuCypher shipped in 7dfe82fb. Exploit is otherwise the original
// attack. The control is the PoC's own test on the unpatched file.
import {
    Exploit,
    NuToken,
    StakingEscrow,
    PoolingStakingContractV2
} from "../patch/src/test/28529-reward-sniffing-mixbytes-none-nucypher-markdown.sol";

contract Finding28529PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NuToken token = e.token();
        PoolingStakingContractV2 pool = e.pool();
        address user1 = address(e.victim());

        assertEq(e.escrow().getAllTokens(address(pool)), 9000, "stake");
        assertEq(token.balanceOf(user1), 100_000, "user1 funded");
        assertEq(token.balanceOf(address(e)), 10_000, "sniffer funded");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");

        vm.expectRevert(bytes("Withdraw deposit and reward must be enabled"));
        e.run();

        assertEq(token.balanceOf(user1), 100_000, "user1 intact");
        assertEq(token.balanceOf(address(e)), 10_000, "sniffer gained nothing");
        assertEq(token.balanceOf(address(pool)), 0, "pool still empty");
        assertEq(e.sniffed(), 0, "no profit recorded");
        console2.log("user1", token.balanceOf(user1));
        console2.log("sniffer", token.balanceOf(address(e)));
        console2.log("pool", token.balanceOf(address(pool)));
    }

    function test_patched_unstakedWithdrawPaysDepositAndReward() public {
        NuToken token = new NuToken();
        StakingEscrow escrow = new StakingEscrow();
        PoolingStakingContractV2 pool = new PoolingStakingContractV2(token, escrow, 1);

        escrow.setAllTokens(9000);
        token.mint(address(this), 100_000);
        token.approve(address(pool), 100_000);
        pool.depositTokens(100_000);
        assertEq(escrow.getAllTokens(address(pool)), 9000, "still staked");
        vm.expectRevert(bytes("Withdraw deposit and reward must be enabled"));
        pool.withdrawAll();
        assertEq(token.balanceOf(address(pool)), 100_000, "deposit stays");
        assertEq(token.balanceOf(address(this)), 0, "not returned yet");

        // Stake is cleared and 10000 of real surplus sits in the pool.
        // The old 9000 is no longer counted, so it is not paid from the deposit.
        escrow.setAllTokens(0);
        token.mint(address(pool), 10_000);
        assertEq(escrow.getAllTokens(address(pool)), 0, "unstaked");
        pool.withdrawAll();

        assertEq(token.balanceOf(address(this)), 109_999, "deposit plus delegator reward");
        assertEq(token.balanceOf(pool.workerOwner()), 1, "worker commission");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
        (uint256 deposited,,) = pool.delegators(address(this));
        assertEq(deposited, 0, "deposit cleared");
        assertEq(pool.totalDepositedTokens(), 0, "total cleared");
        console2.log("returned", token.balanceOf(address(this)));
        console2.log("worker", token.balanceOf(pool.workerOwner()));
        console2.log("pool left", token.balanceOf(address(pool)));
    }
}
