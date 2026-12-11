// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PrimeStrategy.withdraw reads
// the registry's `active` flag and returns 0 for a removed (inactive) strategy, as the
// Shieldify recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals.sol";

// Patch verification for finding 64014 (Prime Vaults: a removed strategy is still
// withdrawn from). The control (the removed strategy is still called on the original
// code) is the PoC's own test,
// test/64014-h-01-removed-strategy-bypass-removal-block-withdrawals_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding64014PatchTest is Test {
    /// Same run, patched vault: after removeStrategy the vault skips the removed
    /// strategy, withdraws 0, and the run's check that it got 100 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SingleAssetStrategy strategy = e.strategy();
        StrategyRegistry registry = e.registry();
        PrimeStrategy vault = e.vault();

        vm.expectRevert(bytes("removed strategy was skipped"));
        e.run();

        // The run was rolled back: the removed strategy was never drained.
        assertEq(strategy.liquidity(), 100, "strategy keeps its 100 units");
        assertEq(e.withdrawnAfterRemoval(), 0, "nothing withdrawn");

        // The same steps outside the exploit's final check: the removed strategy is
        // skipped, the vault withdraws 0 and does not call it.
        registry.addStrategy(address(strategy), StrategyKind.SingleAsset);
        vault.setPriority(address(strategy));
        registry.removeStrategy(address(strategy));
        (StrategyKind kind, bool active) = registry.strategies(address(strategy));
        assertEq(uint256(kind), 0, "deleted entry still reads as SingleAsset");
        assertFalse(active, "deleted entry is inactive");

        uint256 got = vault.withdraw(100);
        assertEq(got, 0, "removed strategy is skipped");
        assertEq(strategy.liquidity(), 100, "removed strategy untouched");
        console2.log("patched withdraw after removal", got);
        console2.log("removed strategy liquidity", strategy.liquidity());
    }

    /// An active strategy is still withdrawn from exactly as before, capped at its
    /// liquidity; re-registering a removed strategy makes it withdrawable again.
    function test_patched_activeStrategyStillWithdraws() public {
        StrategyRegistry registry = new StrategyRegistry();
        SingleAssetStrategy strategy = new SingleAssetStrategy(100);
        PrimeStrategy vault = new PrimeStrategy(registry);

        registry.addStrategy(address(strategy), StrategyKind.SingleAsset);
        vault.setPriority(address(strategy));

        assertEq(vault.withdraw(40), 40, "partial withdrawal");
        assertEq(strategy.liquidity(), 60, "liquidity reduced");
        assertEq(vault.withdraw(100), 60, "capped at remaining liquidity");
        assertEq(strategy.liquidity(), 0, "drained by honest withdrawals");

        // Remove, then re-add: the strategy is live again.
        SingleAssetStrategy s2 = new SingleAssetStrategy(50);
        registry.addStrategy(address(s2), StrategyKind.SingleAsset);
        vault.setPriority(address(s2));
        registry.removeStrategy(address(s2));
        assertEq(vault.withdraw(50), 0, "removed: skipped");
        assertEq(s2.liquidity(), 50, "removed: untouched");
        registry.addStrategy(address(s2), StrategyKind.SingleAsset);
        assertEq(vault.withdraw(50), 50, "re-added: withdrawable again");
        assertEq(s2.liquidity(), 0, "re-added: withdrawn");
    }

    /// A strategy that was never registered (zero entry) is also skipped instead of
    /// being called as a SingleAsset strategy.
    function test_patched_unregisteredStrategySkipped() public {
        StrategyRegistry registry = new StrategyRegistry();
        SingleAssetStrategy strategy = new SingleAssetStrategy(100);
        PrimeStrategy vault = new PrimeStrategy(registry);
        vault.setPriority(address(strategy));

        assertEq(vault.withdraw(100), 0, "unregistered: skipped");
        assertEq(strategy.liquidity(), 100, "unregistered: untouched");
    }
}
