// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the Playground model (patch/fix.diff): the debt market (the model of
// Venus's ERC4626Oracle) prices wUSDM at min(live rate, capped rate), where the capped rate
// grows at most 15% a year from a stored snapshot (Venus's capped CorrelatedTokenOracle).
// Everything else, including the vault and the exploit, is byte-for-byte the original model.
import {
    MiniToken,
    MiniWusdmVault,
    MiniCollateralMarket,
    MiniDebtMarket,
    MiniAavePool,
    VenusZkSyncExploit
} from "../patch/src/test/2025-02-Venus_ZKSync.sol";
// The ORIGINAL model, for the control test.
import {
    MiniToken as VulnMiniToken,
    MiniWusdmVault as VulnMiniWusdmVault,
    MiniCollateralMarket as VulnMiniCollateralMarket,
    MiniDebtMarket as VulnMiniDebtMarket,
    MiniAavePool as VulnMiniAavePool,
    VenusZkSyncExploit as VulnVenusZkSyncExploit
} from "./2025-02-Venus_ZKSync.sol";

// Patch verification for the Venus (zkSync Era) wUSDM donation model. The real zkSync
// contracts are EraVM bytecode and cannot run here, so - exactly like the Playground
// (config codeOverrides + setup.steps) - the shim contracts are installed at the real
// addresses and seeded with the same state: 2,000,000 USDM backing 2,000,000 wUSDM shares
// (all lent out by the debt market), 5,000 WETH of other suppliers in the collateral
// market, 2,000 WETH of flash-loan liquidity. The block timestamp is the Playground's
// (the bundle's fork block, 2025-02-27). The patched debt market runtime etched here is
// the file the Playground overlay installs: patch/codeoverride/<vUSDM>.hex.
//
// Run: _shared/run_poc.sh 2025-02-Venus_ZKSync_exp -vv
contract VenusZkSyncPatchTest is Test {
    address constant WETH = 0x5AEa5775959fBC2557Cc8789bC1bf90A239D9a91;
    address constant USDM = 0x7715c206A14Ac93Cb1A6c0316A6E5f8aD7c9Dc31;
    address constant WUSDM = 0xA900cbE7739c96D2B153a273953620A701d5442b;
    address constant VWETH = 0x1Fa916C27c7C2c4602124A14C77Dbb40a5FF1BE8;
    address constant VUSDM = 0x183dE3C349fCf546aAe925E1c7F364EA6FB4033c;
    address constant AAVE = 0x78e30497a3c7527d953c6B1E3541b021A98Ac43c;
    address constant ATTACKER = 0x16bE708e257a0dF0F4275eCD9B0f70cE4B45430C;
    uint256 constant FORK_TIMESTAMP = 1740627924; // bundle block.timestamp (zkSync block 56,669,986)
    string constant PATCHED_DEBT_MARKET_RUNTIME = "patch/codeoverride/0x183de3c349fcf546aae925e1c7f364ea6fb4033c.hex";

    uint256 constant VAULT_USDM = 2_000_000 ether;
    uint256 constant OTHER_SUPPLIERS_WETH = 5_000 ether;
    uint256 constant FLASH_POOL_WETH = 2_000 ether;

    // Same constants as the patched MiniDebtMarket.
    uint256 constant SNAPSHOT_MAX_EXCHANGE_RATE = 1 ether;
    uint256 constant GROWTH_RATE_PER_SECOND = uint256(0.15 ether) / 365 days;

    address borrower = makeAddr("honest borrower");
    address liquidator = makeAddr("liquidator");

    function setUp() public {
        vm.warp(FORK_TIMESTAMP);
    }

    function _mapSlot(address key) internal pure returns (bytes32) {
        return keccak256(abi.encode(key, uint256(0)));
    }

    // config setup.steps: the state a fork dump would have provided
    function _seed() internal {
        vm.store(USDM, _mapSlot(WUSDM), bytes32(VAULT_USDM)); // vault's USDM (totalAssets)
        vm.store(WUSDM, _mapSlot(VUSDM), bytes32(VAULT_USDM)); // debt market's wUSDM reserve
        vm.store(WUSDM, bytes32(uint256(2)), bytes32(VAULT_USDM)); // vault totalSupply
        vm.store(WETH, _mapSlot(VWETH), bytes32(OTHER_SUPPLIERS_WETH)); // other suppliers' WETH
        vm.store(WETH, _mapSlot(AAVE), bytes32(FLASH_POOL_WETH)); // flash-loan liquidity
    }

    function _installVulnerable() internal {
        vm.etch(WETH, type(VulnMiniToken).runtimeCode);
        vm.etch(USDM, type(VulnMiniToken).runtimeCode);
        vm.etch(WUSDM, type(VulnMiniWusdmVault).runtimeCode);
        vm.etch(VWETH, type(VulnMiniCollateralMarket).runtimeCode);
        vm.etch(VUSDM, type(VulnMiniDebtMarket).runtimeCode);
        vm.etch(AAVE, type(VulnMiniAavePool).runtimeCode);
        _seed();
    }

    function _applyPatch() internal {
        vm.etch(WETH, type(MiniToken).runtimeCode);
        vm.etch(USDM, type(MiniToken).runtimeCode);
        vm.etch(WUSDM, type(MiniWusdmVault).runtimeCode);
        vm.etch(VWETH, type(MiniCollateralMarket).runtimeCode);
        vm.etch(VUSDM, vm.parseBytes(vm.trim(vm.readFile(PATCHED_DEBT_MARKET_RUNTIME))));
        vm.etch(AAVE, type(MiniAavePool).runtimeCode);
        _seed();
    }

    function _weth(address a) internal view returns (uint256) {
        return MiniToken(WETH).balanceOf(a);
    }

    /// Control: on the original model the donation lifts wUSDM from $1.00 to $1.25 and the
    /// self-liquidation walks away with 114.0625 WETH of other suppliers' collateral.
    function test_vulnerable_donationSelfLiquidationDrainsWeth() public {
        _installVulnerable();
        vm.prank(ATTACKER);
        VulnVenusZkSyncExploit exploit = new VulnVenusZkSyncExploit(ATTACKER);
        vm.prank(ATTACKER);
        exploit.attack();

        assertEq(_weth(ATTACKER), 114.0625 ether, "attacker profit");
        assertEq(_weth(VWETH), OTHER_SUPPLIERS_WETH - 114.0625 ether - 10 ether, "market lost the profit + flash fee");
        assertEq(MiniWusdmVault(WUSDM).convertToAssets(1 ether), 1.25 ether, "donated rate");
        emit log_named_decimal_uint("Vulnerable: attacker WETH profit", _weth(ATTACKER), 18);
        emit log_named_decimal_uint("Vulnerable: collateral market WETH left", _weth(VWETH), 18);
    }

    /// Same attack, patched debt market: the donation still lifts the vault's live rate to
    /// 1.25, but the market prices wUSDM at the cap (1.00 at the snapshot time), so the
    /// attacker's position stays healthy and the self-liquidation reverts. The flash loan,
    /// borrow and donation all roll back.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        vm.prank(ATTACKER);
        VenusZkSyncExploit exploit = new VenusZkSyncExploit(ATTACKER);
        vm.expectRevert(bytes("liquidate: position healthy"));
        vm.prank(ATTACKER);
        exploit.attack();

        assertEq(_weth(ATTACKER), 0, "attacker gains nothing");
        assertEq(_weth(VWETH), OTHER_SUPPLIERS_WETH, "suppliers keep their WETH");
        assertEq(_weth(AAVE), FLASH_POOL_WETH, "flash pool unchanged");
        assertEq(MiniWusdmVault(WUSDM).convertToAssets(1 ether), 1 ether, "vault rate unchanged");
        emit log_named_decimal_uint("Patched: collateral market WETH after the attack", _weth(VWETH), 18);
    }

    function _honestBorrow() internal {
        vm.store(WETH, _mapSlot(borrower), bytes32(uint256(1_000 ether)));
        vm.startPrank(borrower);
        MiniToken(WETH).approve(VWETH, type(uint256).max);
        MiniCollateralMarket(VWETH).mint(1_000 ether);
        MiniDebtMarket(VUSDM).borrow(1_500_000 ether); // $1.5M of $1.6M borrowing power at $1.00
        MiniWusdmVault(WUSDM).transfer(liquidator, 100_000 ether); // the liquidator's repay funds
        vm.stopPrank();
        vm.prank(liquidator);
        MiniWusdmVault(WUSDM).approve(VUSDM, type(uint256).max);
    }

    function _seizeFor(uint256 repay, uint256 price) internal pure returns (uint256) {
        return (((repay * price) / 1 ether) * 1.5 ether / 1 ether) * 1 ether / 2000 ether;
    }

    /// Honest flow: borrowing works, and a year of real yield (+10%, inside the 15%/year cap)
    /// reaches the price uncapped, so an underwater position is liquidated at the true rate.
    function test_patched_yieldWithinCapStillPricesAndLiquidates() public {
        _applyPatch();
        _honestBorrow();
        assertEq(MiniDebtMarket(VUSDM).debtOf(borrower), 1_500_000 ether, "borrowed");

        vm.warp(FORK_TIMESTAMP + 365 days);
        vm.store(USDM, _mapSlot(WUSDM), bytes32(VAULT_USDM * 110 / 100)); // vault yield +10%
        assertEq(MiniWusdmVault(WUSDM).convertToAssets(1 ether), 1.1 ether, "live rate 1.10");

        vm.prank(liquidator);
        MiniDebtMarket(VUSDM).liquidateBorrow(borrower, 100_000 ether, VWETH);
        assertEq(_seizeFor(100_000 ether, 1.1 ether), 82.5 ether);
        assertEq(_weth(liquidator), 82.5 ether, "seized at the true 1.10 rate");
        assertEq(MiniDebtMarket(VUSDM).debtOf(borrower), 1_400_000 ether, "debt repaid");
        assertEq(MiniCollateralMarket(VWETH).collateralOf(borrower), 1_000 ether - 82.5 ether, "collateral seized");
        emit log_named_decimal_uint("Patched: WETH seized at the 1.10 yield rate", _weth(liquidator), 18);
    }

    /// A donation cannot push the price past the cap: at the snapshot time the same
    /// position stays healthy; a year later a donation to a 1.25 live rate is priced at the
    /// cap (~1.15), not at 1.25.
    function test_patched_donationPricedAtCap() public {
        _applyPatch();
        _honestBorrow();

        vm.store(USDM, _mapSlot(WUSDM), bytes32(VAULT_USDM * 125 / 100)); // donation: live rate 1.25
        vm.prank(liquidator);
        vm.expectRevert(bytes("liquidate: position healthy"));
        MiniDebtMarket(VUSDM).liquidateBorrow(borrower, 100_000 ether, VWETH);

        vm.warp(FORK_TIMESTAMP + 365 days);
        uint256 cap = SNAPSHOT_MAX_EXCHANGE_RATE
            + (SNAPSHOT_MAX_EXCHANGE_RATE * GROWTH_RATE_PER_SECOND * 365 days) / 1e18;
        assertApproxEqAbs(cap, 1.15 ether, 1e8, "cap ~1.15 after a year");
        vm.prank(liquidator);
        MiniDebtMarket(VUSDM).liquidateBorrow(borrower, 100_000 ether, VWETH);
        assertEq(_weth(liquidator), _seizeFor(100_000 ether, cap), "seized at the cap");
        assertLt(_weth(liquidator), _seizeFor(100_000 ether, 1.25 ether), "not at the donated rate");
        emit log_named_decimal_uint("Patched: WETH seized at the capped rate", _weth(liquidator), 18);
        emit log_named_decimal_uint("Would be at the donated 1.25 rate", _seizeFor(100_000 ether, 1.25 ether), 18);
    }
}
