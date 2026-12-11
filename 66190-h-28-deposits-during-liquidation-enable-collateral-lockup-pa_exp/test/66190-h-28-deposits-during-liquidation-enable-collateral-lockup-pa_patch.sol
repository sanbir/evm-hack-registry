// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.depositAsset
// reverts with DepositsDisabledDuringLiquidation while underLiquidation[msg.sender] is
// set, as Pashov's H-28 recommends. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/66190-h-28-deposits-during-liquidation-enable-collateral-lockup-pa.sol";

// Patch verification for AuditVault #66190 (Pashov, Regnum Aurum H-28).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66190-h-28-deposits-during-liquidation-enable-collateral-lockup-pa_exp.sol.
//
// Run: forge test --offline -vv
contract Finding66190PatchTest is Test {
    uint256 constant COLLATERAL = 1000 ether;

    /// Same attack, patched pool: the 1 wei deposit after initiateLiquidation reverts,
    /// so the adapter balance cannot drift away from the liquidation amount.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        ERC20AssetAdapter adapter = e.adapter();

        vm.expectRevert(LendingPool.DepositsDisabledDuringLiquidation.selector);
        e.run();

        // The whole run is rolled back: nothing is stuck in the adapter and no
        // mismatched balance was recorded.
        assertEq(token.balanceOf(address(adapter)), 0, "adapter holds nothing");
        assertEq(adapter._balances(address(e)), 0, "no balance recorded");
        assertFalse(e.liquidationReverted(), "no failed liquidation");
        assertEq(e.locked(), 0, "nothing locked");
    }

    /// The same steps one by one: the dust deposit is rejected, the recorded balance
    /// stays exactly 1000, so the liquidator's data check still passes and the 1000
    /// can be seized.
    function test_patched_balanceStaysLiquidatable() public {
        Token token = new Token();
        ERC20AssetAdapter adapter = new ERC20AssetAdapter(token);
        LendingPool pool = new LendingPool(adapter);
        adapter.setLendingPool(address(pool));

        address borrower = makeAddr("borrower");
        address liquidator = makeAddr("liquidator");
        token.mint(borrower, COLLATERAL + 1);

        vm.startPrank(borrower);
        token.approve(address(adapter), COLLATERAL + 1);
        pool.openVault();
        pool.depositAsset(address(adapter), abi.encode(COLLATERAL));
        vm.stopPrank();

        pool.initiateLiquidation(borrower, abi.encode(COLLATERAL));
        assertTrue(pool.underLiquidation(borrower), "under liquidation");

        vm.prank(borrower);
        vm.expectRevert(LendingPool.DepositsDisabledDuringLiquidation.selector);
        pool.depositAsset(address(adapter), abi.encode(uint256(1)));

        assertEq(adapter._balances(borrower), COLLATERAL, "balance still 1000");
        assertTrue(adapter.validateLiquidationData(borrower, abi.encode(COLLATERAL)), "liquidation data matches");
        assertEq(token.balanceOf(borrower), 1, "dust stays with the borrower");

        // In this model adapter.seize is onlyLendingPool, so the seize is made from
        // the pool address (StabilityPool cannot call it directly in the PoC model).
        vm.prank(address(pool));
        adapter.seize(borrower, liquidator);
        assertEq(token.balanceOf(liquidator), COLLATERAL, "1000 seized");
        assertEq(token.balanceOf(address(adapter)), 0, "adapter empty");
    }

    /// Deposits outside liquidation are unaffected: several deposits accumulate.
    function test_patched_depositsWorkOutsideLiquidation() public {
        Token token = new Token();
        ERC20AssetAdapter adapter = new ERC20AssetAdapter(token);
        LendingPool pool = new LendingPool(adapter);
        adapter.setLendingPool(address(pool));

        token.mint(address(this), 300 ether);
        token.approve(address(adapter), 300 ether);
        pool.openVault();
        pool.depositAsset(address(adapter), abi.encode(uint256(100 ether)));
        pool.depositAsset(address(adapter), abi.encode(uint256(200 ether)));

        assertEq(adapter._balances(address(this)), 300 ether, "balance accumulates");
        assertEq(token.balanceOf(address(adapter)), 300 ether, "tokens in adapter");
        assertTrue(adapter.validateLiquidationData(address(this), abi.encode(uint256(300 ether))), "data matches");
    }
}
