// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Config allows
// CLAIMABLE_COLLATERAL_FACTOR and caps it at 100% (GMX commit 3099774), and
// MarketBank.claimCollateral reverts only when nothing is left to claim (`<=`,
// GMX commit e5e13fe). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/18636-h-10-collateral-cannot-be-claimed-because-there-is-no-mechan.sol";

// Patch verification for finding 18636 (GMX H-10, claimable collateral cannot be claimed).
// The control (the collateral stays stuck on the original code) is the PoC's own test,
// test/18636-h-10-collateral-cannot-be-claimed-because-there-is-no-mechan_exp.sol.
//
// Run: forge test --offline -vv
contract Finding18636PatchTest is Test {
    address internal constant TRADER = 0x2222222222222222222222222222222222222222;
    uint256 internal constant N = 1000 ether;
    uint256 internal constant TIME_KEY = 1;

    function _factorData(address bank, address token) internal pure returns (bytes memory) {
        return abi.encode(bank, token, TIME_KEY, TRADER);
    }

    /// Same run, patched code: the keeper's setUint now succeeds, so the run's own check
    /// that the keeper is locked out (`require(factorSet == false, "factor set")`) reverts.
    /// Then the same state is replayed: the keeper releases the collateral and the trader
    /// is paid the full 1000 USDC; nothing stays stuck in the market.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarketBank bank = e.bank();
        CollateralToken token = e.token();
        Config config = e.config();

        vm.expectRevert(bytes("factor set"));
        e.run();

        assertTrue(config.allowedBaseKeys(Keys.CLAIMABLE_COLLATERAL_FACTOR), "factor key allowed");

        // Replay the run's steps on the same contracts. The Exploit is the config keeper.
        bank.credit(TRADER, TIME_KEY, N);
        assertEq(token.balanceOf(address(bank)), N, "1000 USDC escrowed");

        // Before the keeper releases anything, the claim correctly has nothing to pay.
        vm.expectRevert(abi.encodeWithSelector(MarketBank.CollateralAlreadyClaimed.selector, 0, 0));
        bank.claimCollateral(address(bank), address(token), TIME_KEY, TRADER, TRADER);

        vm.prank(address(e));
        config.setUint(Keys.CLAIMABLE_COLLATERAL_FACTOR, _factorData(address(bank), address(token)), 1e30);
        uint256 factor =
            e.dataStore().getUint(Keys.claimableCollateralFactorKey(address(bank), address(token), TIME_KEY, TRADER));
        assertEq(factor, 1e30, "factor set to 100%");

        uint256 paid = bank.claimCollateral(address(bank), address(token), TIME_KEY, TRADER, TRADER);
        console2.log("patched factor", factor);
        console2.log("patched paid", paid);
        console2.log("patched market balance", token.balanceOf(address(bank)));

        assertEq(paid, N, "claim pays 1000");
        assertEq(token.balanceOf(TRADER), N, "trader received 1000 USDC");
        assertEq(token.balanceOf(address(bank)), 0, "nothing stuck in the market");
    }

    /// The claim still works as GMX intends: a partial factor pays that share, raising it
    /// pays only the difference, a repeat claim pays nothing, and the keeper cannot set a
    /// factor above 100% or use a key that is still not allowed.
    function test_patched_partialClaimAndGuardsStillWork() public {
        CollateralToken token = new CollateralToken();
        DataStore store = new DataStore();
        MarketBank bank = new MarketBank(store, token);
        Config config = new Config(store, address(this));
        bytes memory data = _factorData(address(bank), address(token));

        bank.credit(TRADER, TIME_KEY, N);

        // 50%: the trader can claim 500.
        config.setUint(Keys.CLAIMABLE_COLLATERAL_FACTOR, data, 5e29);
        assertEq(bank.claimCollateral(address(bank), address(token), TIME_KEY, TRADER, TRADER), 500 ether, "50% pays 500");
        assertEq(token.balanceOf(TRADER), 500 ether, "trader has 500");

        // A second claim at the same factor has nothing left to pay.
        vm.expectRevert(abi.encodeWithSelector(MarketBank.CollateralAlreadyClaimed.selector, 500 ether, 500 ether));
        bank.claimCollateral(address(bank), address(token), TIME_KEY, TRADER, TRADER);

        // 100%: only the remaining 500 is paid.
        config.setUint(Keys.CLAIMABLE_COLLATERAL_FACTOR, data, 1e30);
        assertEq(bank.claimCollateral(address(bank), address(token), TIME_KEY, TRADER, TRADER), 500 ether, "rest is 500");
        assertEq(token.balanceOf(TRADER), N, "trader has 1000");
        assertEq(token.balanceOf(address(bank)), 0, "market escrow released");

        // Above 100% would pay more than was recorded: rejected.
        vm.expectRevert(
            abi.encodeWithSelector(
                Config.ConfigValueExceedsAllowedRange.selector, Keys.CLAIMABLE_COLLATERAL_FACTOR, 1e30 + 1
            )
        );
        config.setUint(Keys.CLAIMABLE_COLLATERAL_FACTOR, data, 1e30 + 1);

        // Other unlisted keys are still rejected, and only the keeper may write.
        vm.expectRevert(abi.encodeWithSelector(Config.InvalidBaseKey.selector, Keys.CLAIMABLE_COLLATERAL_AMOUNT));
        config.setUint(Keys.CLAIMABLE_COLLATERAL_AMOUNT, data, 1);
        vm.prank(TRADER);
        vm.expectRevert(Config.Unauthorized.selector);
        config.setUint(Keys.CLAIMABLE_COLLATERAL_FACTOR, data, 1e30);
    }
}
