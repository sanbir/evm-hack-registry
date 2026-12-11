// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElytraUnstakingVaultV1.receiveFromStrategy
// also calls ElytraDepositPoolV1.decreaseStrategyAllocation, as Pashov's H-01 recommends, so assets a
// strategy returns to the vault stop being counted in assetsAllocatedToStrategies. The vault gains an
// appended depositPool slot and setter, and the Exploit's buggy scenario wires it (one setup line).
import "../patch/src/test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul.sol";

// Patch verification for finding 63544 (Elytra H-01, TVL double-counts strategy returns).
// The control (TVL double-counts on the original code) is the PoC's own test,
// test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul_exp.sol.
//
// Run offline: forge test --offline -vv
contract ElytraTVLDoubleCountPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    struct Deployment {
        MiniToken asset;
        ElytraConfig config;
        ElytraDepositPoolV1 pool;
        ElytraUnstakingVaultV1 vault;
        ElytraStrategyStub strat;
    }

    /// Deploys and wires the protocol exactly like the Exploit's buggy scenario.
    function _deploy() internal returns (Deployment memory d) {
        d.asset = new MiniToken("Asset", "AST");
        d.config = new ElytraConfig();
        d.pool = new ElytraDepositPoolV1(address(d.config));
        d.vault = new ElytraUnstakingVaultV1();
        d.strat = new ElytraStrategyStub();
        d.config.setContract(ElytraConstants.ELYTRA_UNSTAKING_VAULT, address(d.vault));
        d.vault.setStrategy(address(d.strat));
        d.vault.setDepositPool(address(d.pool));
    }

    /// Same attack, patched vault: the Exploit's run() ends in its own harm check
    /// require(buggyTVL == 200 ether), which now fails because TVL is the true 100e18.
    /// The same sequence replayed step by step shows TVL equals real holdings.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("buggy TVL not double-counted"));
        e.run();

        // Same calls as run()'s buggy scenario: allocate 100e18, strategy returns all of it.
        Deployment memory d = _deploy();
        d.asset.mint(address(d.pool), 100 ether);
        d.pool.allocateToStrategy(address(d.asset), address(d.strat), 100 ether);
        d.strat.returnToVault(address(d.asset), address(d.vault), 100 ether);

        uint256 real = d.asset.balanceOf(address(d.pool)) + d.asset.balanceOf(address(d.vault));
        assertEq(real, 100 ether, "real holdings are 100e18");
        assertEq(d.pool.getTotalAssetTVL(address(d.asset)), real, "TVL equals real holdings, no phantom 100e18");
        assertEq(d.pool.assetsAllocatedToStrategies(address(d.asset)), 0, "allocation settled on return");
        assertEq(d.vault.getClaimableAssets(address(d.asset)), 100 ether, "vault still credits the returned assets");
    }

    /// Honest flow: a partial return moves exactly the returned amount from the pool's
    /// strategy allocation to the vault's claimable, TVL stays the true total, and the
    /// access checks on both sides still hold.
    function test_patched_partialReturnKeepsTVLExact() public {
        Deployment memory d = _deploy();
        d.asset.mint(address(d.pool), 150 ether);
        d.pool.allocateToStrategy(address(d.asset), address(d.strat), 100 ether);
        assertEq(d.pool.getTotalAssetTVL(address(d.asset)), 150 ether, "TVL after allocation");

        d.strat.returnToVault(address(d.asset), address(d.vault), 40 ether);
        assertEq(d.pool.assetsAllocatedToStrategies(address(d.asset)), 60 ether, "60e18 still at the strategy");
        assertEq(d.vault.getClaimableAssets(address(d.asset)), 40 ether, "40e18 claimable in the vault");
        assertEq(d.pool.getTotalAssetTVL(address(d.asset)), 150 ether, "TVL unchanged by the return");
        assertEq(d.asset.balanceOf(address(d.strat)), 60 ether, "strategy holds the rest");

        // Only the strategy may report returns; only the vault may settle allocations.
        vm.expectRevert(bytes("not strategy"));
        d.vault.receiveFromStrategy(address(d.asset), 1 ether);
        vm.expectRevert(bytes("only unstaking vault"));
        d.pool.decreaseStrategyAllocation(address(d.asset), 1 ether);
    }
}
