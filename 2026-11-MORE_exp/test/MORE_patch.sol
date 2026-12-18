// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";

// Patch test for the MORE Markets stale e-mode flash borrow (Flow EVM, 2026-11-16).
//
// The fix is in the FlashLoanLogic library that the MORE Pool delegatecalls
// (0xbeA39a60a6265D3Fd2E0C0C222f6cc27909Cd17b). When a flash loan is kept as debt,
// executeFlashLoan now reads the borrower's e-mode category from the pool after the
// callback, instead of the copy Pool.flashLoan took before it. The patched runtime
// is built by patch/build-runtime.py from patch/src/ and etched over the library.

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

struct EModeCategory {
    uint16 ltv;
    uint16 liquidationThreshold;
    uint16 liquidationBonus;
    address priceSource;
    string label;
}

interface IPool {
    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;
    function flashLoan(
        address receiverAddress,
        address[] calldata assets,
        uint256[] calldata amounts,
        uint256[] calldata interestRateModes,
        address onBehalfOf,
        bytes calldata params,
        uint16 referralCode
    ) external;
    function setUserEMode(uint8 categoryId) external;
    function getUserEMode(address user) external view returns (uint256);
    function getEModeCategoryData(uint8 id) external view returns (EModeCategory memory);
    function getConfiguration(address asset) external view returns (uint256);
}

interface IPriceOracle {
    function getAssetPrice(address asset) external view returns (uint256);
}

/// An honest borrower: supplies ankrFLOW, then takes a WFLOW flash loan as variable
/// debt (interestRateMode 2). `leaveEMode` makes the callback switch the account to
/// e-mode 0 first, as the exploit's callback does.
contract FlashBorrower {
    IPool internal immutable pool;
    address internal immutable collateral;
    bool internal leaveEMode;

    constructor(IPool _pool, address _collateral) {
        pool = _pool;
        collateral = _collateral;
    }

    function supplyCollateral(uint256 amount, uint8 eMode) external {
        IERC20(collateral).approve(address(pool), amount);
        pool.supply(collateral, amount, address(this), 0);
        if (eMode != 0) pool.setUserEMode(eMode);
    }

    function flashBorrow(address asset, uint256 amount, bool _leaveEMode) external {
        leaveEMode = _leaveEMode;
        address[] memory assets = new address[](1);
        assets[0] = asset;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = amount;
        uint256[] memory modes = new uint256[](1);
        modes[0] = 2;
        pool.flashLoan(address(this), assets, amounts, modes, address(this), "", 0);
    }

    function executeOperation(address[] calldata, uint256[] calldata, uint256[] calldata, address, bytes calldata)
        external
        returns (bool)
    {
        require(msg.sender == address(pool), "only pool");
        if (leaveEMode) pool.setUserEMode(0);
        return true;
    }
}

contract MORE_patch is Test {
    address internal constant ATTACKER = 0xe1eA6F2365215389f9DCd50a51c974313BF6785C;
    address internal constant HELPER = 0x9a8cC604b3534eAA1A8627c1D6f6084857Bf2765;
    IPool internal constant POOL = IPool(0xbC92aaC2DBBF42215248B5688eB3D3d2b32F2c8d);
    address internal constant VAULT = 0x02BF4bd075c1b7C8D85F54777eaAA3638135c059; // aWFLOW
    address internal constant WFLOW = 0xd3bF53DAC106A0290B0483EcBC89d40FcC961f3e;
    address internal constant ANKRFLOW = 0x1b97100eA1D7126C4d60027e231EA4CB25314bdb;
    // Variable debt token of the WFLOW reserve and the pool's price oracle (read from the fork).
    address internal constant VARIABLE_DEBT_WFLOW = 0x8ba0641DBB9Cd2dBEDFCb8f9F179D88289F6b6C0;
    IPriceOracle internal constant ORACLE = IPriceOracle(0x7287f12c268d7Dff22AAa5c2AA242D7640041cB1);
    // FlashLoanLogic library linked into the Pool implementation 0x91eb…806b.
    address internal constant FLASH_LOAN_LOGIC = 0xbeA39a60a6265D3Fd2E0C0C222f6cc27909Cd17b;
    string internal constant PATCHED_RUNTIME = "patch/runtime/0xbea39a60a6265d3fd2e0c0c222f6cc27909cd17b.hex";

    bytes internal constant CALLDATA =
        hex"5898128d000000000000000000000000000000000000000000000000000000000000000e0000000000000000000000000000000000000000000c685fa11e01ec6f000000000000000000000000000000000000000000000000000000171782e3472ce80000000000000000000000000000000000000000000003afb46e74803ef9a29ba1";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8562", 85_326_750);
    }

    function _applyPatch() internal {
        vm.etch(FLASH_LOAN_LOGIC, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (bool ok, bytes memory err) {
        vm.prank(ATTACKER, ATTACKER);
        (ok, err) = HELPER.call{gas: 16_000_000}(CALLDATA);
    }

    // ---- control: original code -------------------------------------------------

    function test_vulnerable_selfLiquidationDrainsReserve() public {
        uint256 attackerBefore = IERC20(WFLOW).balanceOf(ATTACKER);
        uint256 vaultBefore = IERC20(WFLOW).balanceOf(VAULT);

        (bool ok,) = _attack();
        assertTrue(ok, "replay reverted");

        uint256 gained = IERC20(WFLOW).balanceOf(ATTACKER) - attackerBefore;
        uint256 lost = vaultBefore - IERC20(WFLOW).balanceOf(VAULT);
        emit log_named_decimal_uint("attacker WFLOW gained", gained, 18);
        emit log_named_decimal_uint("aWFLOW reserve WFLOW lost", lost, 18);
        assertEq(gained, 4547469353476318970231022, "attacker WFLOW");
        assertEq(lost, 5924534690155713161770772, "reserve WFLOW");
    }

    function test_vulnerable_leaveEModeInCallbackBorrowsAtEModeLtv() public {
        // Minimal form of the bug: the account is in e-mode 0 when the debt is booked,
        // yet a borrow above the normal ankrFLOW LTV (78.5%) is accepted.
        FlashBorrower b = _borrower(1_000 ether);
        b.flashBorrow(WFLOW, 1_100 ether, true);
        assertEq(POOL.getUserEMode(address(b)), 0, "e-mode left");
        assertEq(IERC20(WFLOW).balanceOf(address(b)), 1_100 ether, "borrowed");
        uint256 ltv = _debtToCollateralBps(b, 1_000 ether);
        emit log_named_uint("debt / collateral value (bps), booked at e-mode 0", ltv);
        assertGt(ltv, 7850, "above the normal ankrFLOW LTV");
    }

    // ---- patched code ----------------------------------------------------------------

    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 attackerBefore = IERC20(WFLOW).balanceOf(ATTACKER);
        uint256 vaultBefore = IERC20(WFLOW).balanceOf(VAULT);

        (bool ok, bytes memory err) = _attack();
        assertFalse(ok, "attack must revert");
        // The WFLOW debt is now checked at e-mode 0: Errors.COLLATERAL_CANNOT_COVER_NEW_BORROW.
        assertEq(err, abi.encodeWithSignature("Error(string)", "36"), "revert reason");
        emit log_string("attack reverted with \"36\" (COLLATERAL_CANNOT_COVER_NEW_BORROW)");

        emit log_named_decimal_uint("attacker WFLOW gained", IERC20(WFLOW).balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("aWFLOW reserve WFLOW", IERC20(WFLOW).balanceOf(VAULT), 18);
        assertEq(IERC20(WFLOW).balanceOf(ATTACKER), attackerBefore, "attacker gained WFLOW");
        assertEq(IERC20(WFLOW).balanceOf(VAULT), vaultBefore, "reserve lost WFLOW");
    }

    function test_patched_eModeFlashDebtStillWorks() public {
        _applyPatch();
        // An account that stays in e-mode 1 still opens flash-loan debt at the e-mode
        // LTV (97%): 1,100 WFLOW against 1,000 ankrFLOW is above the normal 78.5% LTV.
        FlashBorrower b = _borrower(1_000 ether);
        b.flashBorrow(WFLOW, 1_100 ether, false);
        assertEq(POOL.getUserEMode(address(b)), 1, "still in e-mode 1");
        assertEq(IERC20(WFLOW).balanceOf(address(b)), 1_100 ether, "borrowed");
        uint256 ltv = _debtToCollateralBps(b, 1_000 ether);
        emit log_named_uint("debt / collateral value (bps), e-mode 1", ltv);
        assertGt(ltv, 7850, "above the normal LTV");
        assertLe(ltv, 9700, "within the e-mode LTV");
    }

    function test_patched_leaveEModeInCallbackUsesNormalLtv() public {
        _applyPatch();
        // The same e-mode-sized borrow is refused once the callback leaves e-mode ...
        FlashBorrower b = _borrower(1_000 ether);
        vm.expectRevert(bytes("36")); // COLLATERAL_CANNOT_COVER_NEW_BORROW
        b.flashBorrow(WFLOW, 1_100 ether, true);

        // ... while a borrow inside the normal LTV still goes through, booked at e-mode 0.
        b.flashBorrow(WFLOW, 900 ether, true);
        assertEq(POOL.getUserEMode(address(b)), 0, "e-mode left");
        assertEq(IERC20(WFLOW).balanceOf(address(b)), 900 ether, "borrowed");
        uint256 ltv = _debtToCollateralBps(b, 1_000 ether);
        emit log_named_uint("debt / collateral value (bps), e-mode 0", ltv);
        assertLe(ltv, 7850, "within the normal LTV");
    }

    /// WFLOW variable debt of `b` over the value of its ankrFLOW collateral, in bps,
    /// priced with the pool's oracle (e-mode 1 has no price source of its own).
    function _debtToCollateralBps(FlashBorrower b, uint256 collateral) internal view returns (uint256) {
        uint256 debt = IERC20(VARIABLE_DEBT_WFLOW).balanceOf(address(b));
        assertGt(debt, 0, "debt booked");
        return (debt * ORACLE.getAssetPrice(WFLOW) * 10_000) / (collateral * ORACLE.getAssetPrice(ANKRFLOW));
    }

    function _borrower(uint256 collateral) internal returns (FlashBorrower b) {
        b = new FlashBorrower(POOL, ANKRFLOW);
        deal(ANKRFLOW, address(b), collateral);
        b.supplyCollateral(collateral, 1);
    }
}
