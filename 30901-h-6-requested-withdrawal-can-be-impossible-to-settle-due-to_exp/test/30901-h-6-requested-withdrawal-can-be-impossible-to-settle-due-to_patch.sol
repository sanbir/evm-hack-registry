// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the Coordinator records the
// amount being redeemed and values it in strategy shares only at settlement time, the
// approach Rio shipped for this finding. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/30901-h-6-requested-withdrawal-can-be-impossible-to-settle-due-to.sol";

// Patch verification for finding 30901 (Rio Network H-6). The control (settlement gets
// stuck on the original code) is the PoC's own test,
// test/30901-h-6-requested-withdrawal-can-be-impossible-to-settle-due-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract WithdrawalSettlesAfterAppreciationPatchTest is Test {
    /// Same attack, patched Coordinator: settlement no longer reverts, so Exploit.run()
    /// fails its own "settlement should be stuck" check. The same steps replayed against
    /// the Exploit's stack show Bob's withdrawal settles from the pool.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();

        vm.expectRevert(bytes("harm not demonstrated: settlement should be stuck"));
        exploit.run();

        // Replay the attack's steps one by one on the same deployed stack.
        Strategy strategy = exploit.strategy();
        DepositPool pool = exploit.depositPool();
        OperatorRegistry operators = exploit.operatorRegistry();
        Coordinator coord = exploit.coordinator();

        pool.receiveDeposit(100e18);
        assertEq(coord.requestWithdrawal(100e18), 100e18, "request valued 1:1");
        strategy.donate(10_000e18);
        assertGt(exploit.assetRegistry().convertFromSharesToAsset(1e18), 1e18, "rate appreciated");

        coord.rebalance(); // settles: no INCORRECT_NUMBER_OF_SHARES_QUEUED

        assertEq(coord.assetsOwedCurrentEpoch(), 0, "withdrawal settled");
        assertEq(coord.sharesOwedCurrentEpoch(), 0, "no shares still owed");
        // The pool paid the withdrawal (it keeps at most rounding dust from the share round trip).
        assertLt(pool.poolBalance(), 1e15, "pool paid out the withdrawal");
        console.log("pool balance left after settlement (wei):", pool.poolBalance());
        // Operators' real shares were not touched: the pool alone covered the claim.
        assertEq(operators.operatorShares(), 5e18, "operator shares untouched");
    }

    /// A withdrawal bigger than the idle pool still settles after the rate rises: the pool
    /// pays what it holds and the operators cover the real remainder, both at the new rate.
    function test_patched_operatorsCoverRealShortfallAfterAppreciation() public {
        (Strategy strategy, AssetRegistry registry, DepositPool pool, OperatorRegistry operators, Coordinator coord) =
            _deploy();

        uint256 aliceShares = strategy.deposit(5e18);
        operators.allocate(aliceShares); // 5e18 shares at 1:1

        pool.receiveDeposit(100e18);
        coord.requestWithdrawal(104e18); // 100e18 idle + 4e18 of Alice's deployed value

        strategy.donate(5e18); // rate 1 share = 2 assets
        assertEq(registry.convertFromSharesToAsset(1e18), 2e18, "rate doubled");
        assertEq(coord.sharesOwedCurrentEpoch(), 52e18, "claim valued at the new rate");

        coord.rebalance();

        assertEq(coord.assetsOwedCurrentEpoch(), 0, "withdrawal settled");
        assertEq(pool.poolBalance(), 0, "pool sent its whole balance (50e18 shares worth)");
        assertEq(operators.operatorShares(), 3e18, "operators queued the 2e18-share remainder");
    }

    /// Without any rate change the patched Coordinator behaves exactly like the original.
    function test_patched_noAppreciationSettlesCleanly() public {
        (Strategy strategy,, DepositPool pool, OperatorRegistry operators, Coordinator coord) = _deploy();
        operators.allocate(strategy.deposit(5e18));

        pool.receiveDeposit(100e18);
        assertEq(coord.requestWithdrawal(40e18), 40e18, "1:1 share value");
        coord.rebalance();

        assertEq(coord.assetsOwedCurrentEpoch(), 0, "withdrawal settled");
        assertEq(pool.poolBalance(), 60e18, "pool paid exactly 40e18");
        assertEq(operators.operatorShares(), 5e18, "operator shares untouched");
    }

    function _deploy()
        internal
        returns (Strategy strategy, AssetRegistry registry, DepositPool pool, OperatorRegistry operators, Coordinator coord)
    {
        strategy = new Strategy();
        registry = new AssetRegistry(address(strategy));
        pool = new DepositPool(address(registry));
        operators = new OperatorRegistry();
        coord = new Coordinator(address(registry), address(pool), address(operators));
    }
}
