// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositETH.withdraw adds the
// paid-out amount to ethWithdrawn and burns the shares from nETHMinted before the transfer,
// as the Pashov recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki.sol";

// Patch verification for finding 44980 (DepositETH share price ignores withdrawals).
// The control (Carol is underpaid on the original code) is the PoC's own test,
// test/44980-c-03-inaccurate-share-price-due-to-lack-of-withdrawal-tracki_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44980PatchTest is Test {
    uint256 internal constant ONE = 1e18;
    uint256 internal constant REWARD = 5e16;

    /// Same run, patched vault: withdraw now records Alice's exit, so the run's check that
    /// ethWithdrawn stayed 0 fails and the whole run is rolled back. Replaying the same
    /// steps by hand on the same patched vault pays Carol the whole second reward.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        DepositETH vault = e.vault();
        Carol carol = e.carol();

        vm.expectRevert(bytes("withdrawals untracked"));
        e.run();

        // Rolled back: nothing deposited, nothing stuck.
        assertEq(e.carolOut(), 0, "no underpaid payout recorded");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.ethWithdrawn(), 0, "nothing withdrawn");

        // The same seven steps on the same patched vault, with this test as Alice.
        token.mint(address(this), ONE);
        token.approve(address(vault), ONE);
        vault.deposit(ONE);
        vault.earn(REWARD);
        token.mint(address(vault), 1);
        uint256 aliceOut = vault.withdraw(vault.sharesOf(address(this)));
        assertEq(aliceOut, 1050000000000000001, "alice still rounds up by 1 wei");
        assertEq(vault.ethWithdrawn(), aliceOut, "alice's exit recorded");
        assertEq(vault.nETHMinted(), 0, "alice's shares burned");

        token.mint(address(carol), ONE);
        carol.approveAndDeposit(vault, token, ONE);
        vault.earn(REWARD);
        uint256 carolOut = carol.withdrawAll(vault);

        console2.log("patched carolOut");
        console2.log(carolOut);
        assertEq(carolOut, ONE + REWARD - 1, "carol gets 1.05 ETH minus alice's rounding wei");
        assertGt(carolOut, 1024390243902439024, "more than the vulnerable 1.024 ETH");
        assertEq(token.balanceOf(address(carol)), carolOut, "carol balance");
        assertEq(token.balanceOf(address(vault)), 1, "only the donated rounding wei remains");
        assertEq(vault.nETHMinted(), 0, "every share burned");
        assertEq(vault.ethWithdrawn(), aliceOut + carolOut, "both exits recorded");
    }

    /// Two depositors share rewards pro rata, a partial withdrawal in between keeps the price
    /// right for the shares still in the vault, and the vault is emptied exactly.
    function test_patched_partialWithdrawalKeepsRewardsProRata() public {
        Token token = new Token();
        DepositETH vault = new DepositETH(token);
        Carol bob = new Carol();

        token.mint(address(this), ONE);
        token.approve(address(vault), ONE);
        vault.deposit(ONE);
        token.mint(address(bob), ONE);
        bob.approveAndDeposit(vault, token, ONE);
        assertEq(vault.sharesOf(address(bob)), ONE, "bob minted at the 1:1 price");

        vault.earn(1e17);
        assertEq(vault.sharePrice(), 952380952380952380, "2 shares over 2.1 ETH");

        // Alice exits with half of her shares: 0.5 * 1.05 ETH.
        uint256 aliceFirst = vault.withdraw(ONE / 2);
        assertEq(aliceFirst, 525000000000000000, "half of alice's 1.05 ETH");
        assertEq(vault.ethWithdrawn(), aliceFirst, "partial exit recorded");
        assertEq(vault.nETHMinted(), ONE + ONE / 2, "half of alice's shares burned");

        // The second 0.1 ETH reward is split 2:1 between Bob's 1e18 and Alice's 0.5e18 shares.
        vault.earn(1e17);
        assertEq(vault.sharePrice(), 895522388059701492, "1.5 shares over 1.675 ETH");

        uint256 bobOut = bob.withdrawAll(vault);
        uint256 aliceSecond = vault.withdraw(vault.sharesOf(address(this)));
        assertEq(bobOut, 1116666666666666667, "bob: 1.05 + 2/3 of 0.1");
        assertEq(aliceSecond, 558333333333333333, "alice: 0.525 + 1/3 of 0.1");
        assertEq(aliceFirst + aliceSecond + bobOut, 2.2e18, "deposits plus rewards paid out");
        assertEq(token.balanceOf(address(vault)), 0, "nothing stuck");
        assertEq(vault.nETHMinted(), 0, "every share burned");
        assertEq(vault.ethWithdrawn(), 2.2e18, "every exit recorded");
    }

    /// A depositor exits with profit while shares are still outstanding, so ethWithdrawn
    /// (which includes paid-out rewards) exceeds ethDeposited. The price line adds the rewards
    /// before subtracting the withdrawals, so later rewards can still be distributed and the
    /// remaining shares redeem exactly what is left in the vault.
    function test_patched_earnAfterProfitableExit() public {
        Token token = new Token();
        DepositETH vault = new DepositETH(token);

        token.mint(address(this), ONE);
        token.approve(address(vault), ONE);
        vault.deposit(ONE);
        vault.earn(1e17);
        assertEq(vault.sharePrice(), 909090909090909090, "1 share over 1.1 ETH");

        // Exit with 95% of the shares: 0.95 * 1.1 ETH (+1 wei rounding).
        uint256 first = vault.withdraw(ONE * 95 / 100);
        assertEq(first, 1045000000000000001, "0.95 of 1.1 ETH");
        assertGt(vault.ethWithdrawn(), vault.ethDeposited(), "withdrawn exceeds deposited");
        assertEq(vault.nETHMinted(), 5e16, "0.05 shares still outstanding");

        // Without the reorder, ethDeposited - ethWithdrawn underflows here and earn reverts.
        vault.earn(1e16);
        assertEq(vault.sharePrice(), 769230769230769242, "0.05 shares over 0.065 ETH");

        uint256 rest = vault.withdraw(vault.sharesOf(address(this)));
        assertEq(rest, 64999999999999999, "remaining 0.055 ETH + the 0.01 ETH reward, -1 wei");
        assertEq(first + rest, ONE + 1e17 + 1e16, "deposit plus both rewards paid out");
        assertEq(token.balanceOf(address(vault)), 0, "nothing stuck");
        assertEq(vault.nETHMinted(), 0, "every share burned");
    }
}
