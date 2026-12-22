// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool.depositAsset
// reverts with DepositsDisabledDuringLiquidation once the borrower is marked liquidating,
// the check Pashov recommended for H-28. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/66369-h-28-deposits-during-liquidation-enable-collateral-lockup-pa.sol";

// Patch verification for finding 66369 (H-28, deposits during liquidation lock collateral).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66369-h-28-deposits-during-liquidation-enable-collateral-lockup-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract DepositsDuringLiquidationPatchTest is Test {
    uint256 constant SEED = 1000 ether;

    /// Same attack, patched pool: the 1 wei front-run deposit reverts, so the stored
    /// balance keeps matching the liquidator's amount and the 1000 COL can be seized.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        ERC20AssetAdapter adapter = e.adapter();
        LendingPool pool = e.pool();
        StabilityPool stability = e.stability();

        // The exploit's own run() now stops at the front-run deposit.
        vm.expectRevert(DepositsDisabledDuringLiquidation.selector);
        e.run();
        assertEq(token.balanceOf(address(e)), SEED + 1, "exploit state rolled back");
        assertEq(token.balanceOf(address(adapter)), 0, "nothing escrowed by the reverted run");

        // The same sequence, step by step, on the same deployed system.
        token.mint(address(this), SEED + 1);
        token.approve(address(adapter), SEED + 1);
        pool.openAndSeed(abi.encode(SEED));
        pool.beginLiquidation(address(this));

        vm.expectRevert(DepositsDisabledDuringLiquidation.selector);
        pool.depositAsset(address(adapter), abi.encode(uint256(1)));
        assertEq(adapter.balances(address(this)), SEED, "balance still equals the liquidation amount");
        assertTrue(adapter.validateLiquidationData(address(this), abi.encode(SEED)), "data still matches");

        stability.liquidateBorrower(address(adapter), address(this), abi.encode(SEED));
        assertEq(stability.seized(), SEED, "1000 COL seized");
        assertEq(token.balanceOf(address(stability)), SEED, "stability pool received 1000 COL");
        assertEq(token.balanceOf(address(adapter)), 0, "nothing left locked in the adapter");
        assertEq(adapter.balances(address(this)), 0, "borrower balance cleared");
        assertEq(token.balanceOf(address(this)), 1, "the 1 wei stayed with the borrower");
    }

    /// Deposits still work for a borrower who is not being liquidated, and a liquidation
    /// with the full (seed + top-up) amount seizes everything.
    function test_patched_depositsWorkOutsideLiquidation() public {
        Token token = new Token();
        ERC20AssetAdapter adapter = new ERC20AssetAdapter(token);
        LendingPool pool = new LendingPool(adapter);
        StabilityPool stability = new StabilityPool(token);
        adapter.setPool(address(pool));
        adapter.setStability(address(stability));

        token.mint(address(this), SEED + 250 ether);
        token.approve(address(adapter), SEED + 250 ether);
        pool.openAndSeed(abi.encode(SEED));

        pool.depositAsset(address(adapter), abi.encode(uint256(250 ether)));
        assertEq(adapter.balances(address(this)), SEED + 250 ether, "top-up recorded");
        assertEq(token.balanceOf(address(adapter)), SEED + 250 ether, "top-up escrowed");

        pool.beginLiquidation(address(this));
        stability.liquidateBorrower(address(adapter), address(this), abi.encode(SEED + 250 ether));
        assertEq(stability.seized(), SEED + 250 ether, "full balance seized");
        assertEq(token.balanceOf(address(stability)), SEED + 250 ether, "stability pool received it");
        assertEq(adapter.balances(address(this)), 0, "balance cleared");
    }
}
