// SPDX-License-Identifier: MIT
pragma solidity 0.8.22;

import "forge-std/Test.sol";
// The PATCHED copy of the Playground PoC (patch/fix.diff). Its only functional change
// is that it deploys patch/src/src/Core_logic/borrowLiquidation.sol, where
// liquidationType2 sets depositDetail.liquidated = true and stores it in the Treasury,
// as liquidationType1 does. Every other contract is the original audited source.
import {
    Exploit,
    AutonomintDeployer,
    BorrowingTest,
    Treasury,
    TestUSDaStablecoin,
    IBorrowing,
    IOptions,
    ITreasury,
    IGlobalVariables
} from "../patch/src/test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton.sol";

/// @dev The PoC's own deployment (patched BorrowLiquidation), with the Exploit's steps
/// split into calls so a test can act between them. Deploys in the constructor for the
/// same reason as Exploit: setAdmin requires an address without code.
contract Harness45463 is AutonomintDeployer {
    uint64 internal constant P1000 = 1000e2;

    constructor() {
        _deployAll();
    }

    receive() external payable {}

    function borrowing() external view returns (BorrowingTest) { return A.borrow; }
    function treasury() external view returns (Treasury) { return A.treasury; }
    function usda() external view returns (TestUSDaStablecoin) { return A.usda; }

    function fee(IGlobalVariables.FunctionToDo f, uint128 gas) external view returns (uint256) {
        return _feeA(f, gas);
    }

    /// Exploit.run lines 253-255: 6,000 USDT of CDS liquidity.
    function seedCds() external payable {
        uint256 f = _feeA(IGlobalVariables.FunctionToDo.UPDATE_GLOBAL, 400000);
        A.usdt.mint(address(this), 6000e6);
        A.usdt.approve(address(A.cds), 6000e6);
        A.cds.deposit{value: f}(6000e6, 0, true, 6000e6, P1000);
    }

    /// Exploit.run line 273: the admin (this contract) liquidates via TYPE TWO.
    function liquidateType2(address user, uint64 index) external payable {
        uint256 liqFee = _feeA(IGlobalVariables.FunctionToDo(2), 400000);
        A.borrow.liquidate{value: 1 ether + liqFee}(user, index, 1000, IBorrowing.LiquidationType.TWO);
    }

    function mintUsda(address to, uint256 amount) external {
        A.usda.mint(to, amount);
    }
}

// Patch verification for finding 45463 (Sherlock Autonomint H-10). The control (the
// attack succeeds on the original code) is the PoC's own test,
// test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton_exp.sol.
//
// Run offline: forge test --offline -vv
contract BorrowLiquidationType2PatchTest is Test {
    address internal constant RECIP = 0x0000000000000000000000000000000000012345;
    uint64 internal constant P1000 = 1000e2;

    Harness45463 internal h;
    address internal borrower = makeAddr("borrower");

    function setUp() public {
        // The two linked libraries live at fixed addresses (foundry.toml `libraries`);
        // the Playground injects them via anvil_state, the PoC's AutonomintBase etches them.
        vm.etch(0x0000000000000000000000000000000000000cD5, vm.getDeployedCode("CDSLib.sol:CDSLib"));
        vm.etch(0x0000000000000000000000000000000000000B0b, vm.getDeployedCode("BorrowLib.sol:BorrowLib"));
        vm.deal(address(this), 100 ether);
        vm.deal(borrower, 100 ether);
    }

    receive() external payable {}

    function _openPosition() internal {
        h = new Harness45463();
        vm.deal(address(h), 10 ether);
        h.seedCds();
        uint256 f = h.fee(IGlobalVariables.FunctionToDo.UPDATE_GLOBAL, 400000);
        BorrowingTest b = h.borrowing(); // read before vm.prank: prank applies to the next call
        vm.prank(borrower);
        b.depositTokens{value: 1 ether + f}(
            P1000,
            uint64(block.timestamp),
            IBorrowing.BorrowDepositParams(IOptions.StrikePrice.TEN, 110000, uint256(50622665), IBorrowing.AssetName.ETH, uint256(1 ether))
        );
    }

    function _withdraw() internal {
        h.mintUsda(borrower, 2000e6);
        BorrowingTest b = h.borrowing();
        TestUSDaStablecoin u = h.usda();
        vm.prank(borrower);
        u.approve(address(b), 2000e6);
        uint256 wfee = h.fee(IGlobalVariables.FunctionToDo(1), 350000) + h.fee(IGlobalVariables.FunctionToDo(1), 400000);
        vm.prank(borrower);
        b.withDraw{value: wfee}(RECIP, 1, bytes("0x"), bytes("0x"), P1000, uint64(block.timestamp));
    }

    /// Same Exploit, same calls, patched BorrowLiquidation: the Type-2 liquidation now
    /// records the position as liquidated, so the run's own check (which needs the bug)
    /// reverts and no collateral reaches the payout address.
    function test_patched_exploitBlocked() public {
        Exploit ex = new Exploit();
        uint256 recipBefore = RECIP.balance;
        uint256 mineBefore = address(this).balance;

        vm.expectRevert(bytes("type2 unexpectedly marked liquidated"));
        ex.run{value: 40 ether}();

        assertEq(RECIP.balance, recipBefore, "no collateral paid to the liquidated borrower");
        assertEq(address(this).balance, mineBefore, "attack rolled back");
        assertEq(ex.recipGain(), 0, "no gain recorded");
        console.log("RECIP gain after patched run (wei):", RECIP.balance - recipBefore);
    }

    /// The harm itself: after a Type-2 liquidation the borrower's withdrawal of the
    /// liquidated collateral reverts with Borrow_AlreadyLiquidated and the Treasury
    /// keeps its ETH.
    function test_patched_liquidatedBorrowerCannotWithdraw() public {
        _openPosition();
        h.liquidateType2(borrower, 1);

        ITreasury.GetBorrowingResult memory gb = h.treasury().getBorrowing(borrower, 1);
        assertTrue(gb.depositDetails.liquidated, "Type-2 liquidation is recorded");

        uint256 treasuryBefore = address(h.treasury()).balance;
        vm.expectRevert(IBorrowing.Borrow_AlreadyLiquidated.selector);
        this.withdrawExternal();

        assertEq(RECIP.balance, 0, "no collateral reclaimed");
        assertEq(address(h.treasury()).balance, treasuryBefore, "treasury keeps its ETH");
        console.log("treasury ETH kept (wei):", address(h.treasury()).balance);
    }

    function withdrawExternal() external {
        _withdraw();
    }

    /// The patched liquidation itself still works: the Synthetix hedge is opened as
    /// before, and a second liquidation of the same index is now refused.
    function test_patched_type2LiquidationStillRunsOnce() public {
        _openPosition();
        h.liquidateType2(borrower, 1);
        assertTrue(h.treasury().getBorrowing(borrower, 1).depositDetails.liquidated, "liquidated");

        vm.expectRevert(bytes("Already Liquidated"));
        h.liquidateType2(borrower, 1);
    }

    /// Honest flow through the unchanged withdraw path: a borrower who was NOT
    /// liquidated repays and gets its collateral back.
    function test_patched_healthyBorrowerStillWithdraws() public {
        _openPosition();
        assertFalse(h.treasury().getBorrowing(borrower, 1).depositDetails.liquidated, "not liquidated");
        _withdraw();
        assertGt(RECIP.balance, 0, "collateral returned to the borrower");
        assertTrue(h.treasury().getBorrowing(borrower, 1).depositDetails.withdrawed, "position withdrawn");
        console.log("healthy borrower withdrew (wei):", RECIP.balance);
    }
}
