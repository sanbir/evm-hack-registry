// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): slashQueuedWithdrawal
// increments `i` after the if/else, the change EigenLayer shipped for H-205
// (commit 2cbb4ee). Everything else is the vulnerable file, including Exploit.run.
import "../patch/src/test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta.sol";

// Patch verification for finding 20057 (EigenLayer H-02, misplaced ++i).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/20057-h-02-it-is-impossible-to-slash-queued-withdrawals-that-conta_exp.sol.
//
// Run offline: forge test --offline -vv
contract EigenLayerSlashSkipPatchTest is Test {
    address internal constant RECIPIENT = address(0x4EC1);

    /// Same attack, patched manager: indicesToSkip = [0] really skips the only
    /// strategy, so Exploit.run's check that the skip was ignored reverts and
    /// no funds move.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        assertEq(exploit.benignStrategy().totalShares(), exploit.BENIGN_AMT(), "setup: benign shares");
        assertEq(exploit.maliciousStrategy().totalShares(), exploit.MALICIOUS_AMT(), "setup: malicious shares");
        assertEq(exploit.benignToken().balanceOf(RECIPIENT), 0, "setup: recipient empty");

        vm.expectRevert(bytes("indicesToSkip NOT ignored - bug absent"));
        exploit.run();

        assertEq(exploit.benignToken().balanceOf(RECIPIENT), 0, "skipped strategy not paid");
        assertEq(exploit.benignStrategy().totalShares(), exploit.BENIGN_AMT(), "benign shares untouched");
        assertEq(exploit.maliciousStrategy().totalShares(), exploit.MALICIOUS_AMT(), "malicious shares untouched");
        assertFalse(exploit.skipWasIgnored(), "skip was not ignored");
        assertFalse(exploit.maliciousSlashReverted(), "part 2 never recorded a revert");

        console2.log("recipient balance");
        console2.log(exploit.benignToken().balanceOf(RECIPIENT));
        console2.log("benign shares");
        console2.log(exploit.benignStrategy().totalShares());
        console2.log("malicious shares");
        console2.log(exploit.maliciousStrategy().totalShares());
    }

    /// Honest slashing through the patched loop: an empty skip list pays a benign
    /// strategy; a malicious strategy in the middle can be skipped while its
    /// neighbors are slashed; skipping the only strategy pays nothing; leaving a
    /// reverting strategy off the skip list still reverts.
    function test_patched_skipLetsSlashContinue() public {
        StrategyManager manager = new StrategyManager();
        MockToken token = new MockToken();
        MaliciousStrategy malicious = new MaliciousStrategy(5e18);

        // Empty skip list: the one benign strategy is withdrawn 1:1.
        {
            Strategy benign = _benign(token, 1e18);
            (StrategyManager.QueuedWithdrawal memory q, IERC20[] memory tokens) = _one(benign, token, 1e18);
            manager.slashQueuedWithdrawal(RECIPIENT, q, tokens, new uint256[](0));
            assertEq(token.balanceOf(RECIPIENT), 1e18, "empty skip pays 1e18");
            assertEq(benign.totalShares(), 0, "benign shares withdrawn");
            console2.log("empty skip payout");
            console2.log(token.balanceOf(RECIPIENT));
        }

        // [benign, malicious, benign], skip index 1. Both benign strategies pay;
        // the malicious withdraw is never called, so the slash does not revert.
        {
            Strategy left = _benign(token, 1e18);
            Strategy right = _benign(token, 1e18);
            IStrategy[] memory strategies = new IStrategy[](3);
            strategies[0] = left;
            strategies[1] = malicious;
            strategies[2] = right;
            uint256[] memory shares = new uint256[](3);
            shares[0] = 1e18;
            shares[1] = 5e18;
            shares[2] = 1e18;
            IERC20[] memory tokens = new IERC20[](3);
            tokens[0] = token;
            tokens[1] = IERC20(address(0));
            tokens[2] = token;
            uint256[] memory skip = new uint256[](1);
            skip[0] = 1;
            uint256 beforeBal = token.balanceOf(RECIPIENT);
            manager.slashQueuedWithdrawal(
                RECIPIENT,
                StrategyManager.QueuedWithdrawal({strategies: strategies, shares: shares, depositor: address(this)}),
                tokens,
                skip
            );
            assertEq(token.balanceOf(RECIPIENT) - beforeBal, 2e18, "both neighbors paid");
            assertEq(left.totalShares(), 0, "left withdrawn");
            assertEq(right.totalShares(), 0, "right withdrawn");
            assertEq(malicious.totalShares(), 5e18, "malicious shares not withdrawn");
            console2.log("neighbors paid");
            console2.log(token.balanceOf(RECIPIENT) - beforeBal);
            console2.log("malicious shares after skip");
            console2.log(malicious.totalShares());
        }

        // Skipping the only strategy withdraws nothing.
        {
            Strategy only = _benign(token, 1e18);
            (StrategyManager.QueuedWithdrawal memory q, IERC20[] memory tokens) = _one(only, token, 1e18);
            uint256[] memory skip = new uint256[](1);
            skip[0] = 0;
            uint256 beforeBal = token.balanceOf(RECIPIENT);
            manager.slashQueuedWithdrawal(RECIPIENT, q, tokens, skip);
            assertEq(token.balanceOf(RECIPIENT), beforeBal, "full skip pays nothing");
            assertEq(only.totalShares(), 1e18, "skipped shares stay");
            console2.log("full skip delta");
            console2.log(token.balanceOf(RECIPIENT) - beforeBal);
        }

        // A malicious strategy that is not named in indicesToSkip still reverts the slash.
        {
            IStrategy[] memory strategies = new IStrategy[](1);
            strategies[0] = malicious;
            uint256[] memory shares = new uint256[](1);
            shares[0] = 5e18;
            IERC20[] memory tokens = new IERC20[](1);
            tokens[0] = IERC20(address(0));
            vm.expectRevert(bytes("malicious strategy: withdraw reverts"));
            manager.slashQueuedWithdrawal(
                RECIPIENT,
                StrategyManager.QueuedWithdrawal({strategies: strategies, shares: shares, depositor: address(this)}),
                tokens,
                new uint256[](0)
            );
            assertEq(malicious.totalShares(), 5e18, "reverted slash leaves shares");
            console2.log("recipient after all honest slashes");
            console2.log(token.balanceOf(RECIPIENT));
        }
    }

    function _benign(MockToken token, uint256 amt) internal returns (Strategy s) {
        s = new Strategy(token, amt);
        token.mint(address(s), amt);
    }

    function _one(IStrategy s, IERC20 token, uint256 shares)
        internal
        view
        returns (StrategyManager.QueuedWithdrawal memory q, IERC20[] memory tokens)
    {
        IStrategy[] memory strategies = new IStrategy[](1);
        strategies[0] = s;
        uint256[] memory sh = new uint256[](1);
        sh[0] = shares;
        tokens = new IERC20[](1);
        tokens[0] = token;
        q = StrategyManager.QueuedWithdrawal({strategies: strategies, shares: sh, depositor: address(this)});
    }
}
