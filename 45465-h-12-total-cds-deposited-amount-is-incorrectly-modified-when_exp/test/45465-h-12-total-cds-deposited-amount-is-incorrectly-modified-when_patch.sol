// SPDX-License-Identifier: MIT
pragma solidity 0.8.22;

import {Test, console} from "forge-std/Test.sol";
// The patched copy of the Playground exploit: same Exploit / AutonomintDeployer, but it
// deploys the patched CDSTest from patch/src/src/TestContracts/CopyCDS.sol.
import {AutonomintDeployer, Actor} from "../patch/src/test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when.sol";
import {CDSTest} from "../patch/src/src/TestContracts/CopyCDS.sol";
import {BorrowingTest} from "src/TestContracts/CopyBorrowing.sol";
import {IBorrowing} from "src/interface/IBorrowing.sol";
import {IOptions} from "src/interface/IOptions.sol";
import {IGlobalVariables} from "src/interface/IGlobalVariables.sol";

interface IExploit45465 {
    function run() external payable;
    function got() external view returns (uint256);
    function aggregateAfter() external view returns (uint256);
    function cdsA() external view returns (address);
}

interface ICds45465 {
    function totalCdsDepositedAmount() external view returns (uint256);
    function getTotalCdsDepositedAmount() external view returns (uint256);
}

/// Same protocol deployment as the Playground exploit (patched CDS), with the exploit's
/// steps split into calls that return the numbers instead of asserting the bug.
contract PatchedFlow is AutonomintDeployer {
    uint64 constant P1000 = 1000e2;
    uint64 constant P900 = 900e2;

    Actor public cds2;
    Actor public borrower;

    receive() external payable {}

    constructor() {
        _deployAll(); // in the constructor, so setAdmin(address(this)) passes the EOA check
    }

    function cds() external view returns (address) {
        return address(A.cds);
    }

    function omniTotals() external view returns (uint256 total, uint256 totalWithFees) {
        IGlobalVariables.OmniChainData memory d = A.global.getOmniChainData();
        return (d.totalCdsDepositedAmount, d.totalCdsDepositedAmountWithOptionFees);
    }

    // The omnichain pool net of pending downside, as BorrowLib.calculateRatio and the
    // option-fee split read it.
    function omniNet() external view returns (uint256) {
        IGlobalVariables.OmniChainData memory d = A.global.getOmniChainData();
        return d.totalCdsDepositedAmount - d.downsideProtected;
    }

    // Steps 1-2 of run(): depositor 1 (this contract) 4,000 USDT, depositor 2 6,000 USDT.
    function twoDeposits() public payable {
        uint256 fee = _feeA(IGlobalVariables.FunctionToDo.UPDATE_GLOBAL, 400000);
        cds2 = new Actor();
        A.usdt.mint(address(this), 4000e6);
        A.usdt.approve(address(A.cds), 4000e6);
        A.cds.deposit{value: fee}(4000e6, 0, false, 0, P1000);
        A.usdt.mint(address(cds2), 6000e6);
        cds2.exec(address(A.usdt), 0, abi.encodeWithSelector(A.usdt.approve.selector, address(A.cds), uint256(6000e6)));
        cds2.exec{value: fee}(address(A.cds), fee, abi.encodeWithSelector(CDSTest.deposit.selector, uint128(6000e6), uint128(0), false, uint128(0), P1000));
    }

    // Steps 3-5 of run(): a 3 ETH borrow at 1000, price to 900, depositor 1 withdraws.
    function borrowDropAndWithdraw() external payable returns (uint256 got) {
        uint256 fee = _feeA(IGlobalVariables.FunctionToDo.UPDATE_GLOBAL, 400000);
        borrower = new Actor();
        payable(address(borrower)).transfer(10 ether);
        borrower.exec{value: 3 ether + fee}(
            address(A.borrow),
            3 ether + fee,
            abi.encodeWithSelector(
                BorrowingTest.depositTokens.selector,
                P1000,
                uint64(block.timestamp),
                IBorrowing.BorrowDepositParams(IOptions.StrikePrice.TEN, 110000, uint256(50622665), IBorrowing.AssetName.ETH, uint256(3 ether))
            )
        );
        oracle.setEthPrice18(900e18);
        uint256 before = A.usda.balanceOf(address(this));
        A.cds.withdraw{value: _feeA(IGlobalVariables.FunctionToDo(2), 400000)}(1, P900, 0, 0, "0x");
        got = A.usda.balanceOf(address(this)) - before;
    }

    // The borrower repays and withdraws its 3 ETH at 900: the CDS covers its downside,
    // which is applied to the aggregates on the next CDS call (as in the sibling PoC 45464).
    function borrowerWithdraw() external payable {
        A.usda.mint(address(borrower), 3000e6);
        borrower.exec(address(A.usda), 0, abi.encodeWithSelector(A.usda.approve.selector, address(A.borrow), uint256(3000e6)));
        uint256 wfee = _feeA(IGlobalVariables.FunctionToDo(1), 350000) + _feeA(IGlobalVariables.FunctionToDo(1), 400000);
        borrower.exec{value: wfee}(
            address(A.borrow),
            wfee,
            abi.encodeWithSelector(BorrowingTest.withDraw.selector, address(0x12345), uint64(1), bytes("0x"), bytes("0x"), P900, uint64(block.timestamp))
        );
    }

    // A 3 ETH borrow at 1000, then the price drops to 900 (no CDS withdrawal yet).
    function borrowAndDrop() external payable {
        uint256 fee = _feeA(IGlobalVariables.FunctionToDo.UPDATE_GLOBAL, 400000);
        borrower = new Actor();
        payable(address(borrower)).transfer(10 ether);
        borrower.exec{value: 3 ether + fee}(
            address(A.borrow),
            3 ether + fee,
            abi.encodeWithSelector(
                BorrowingTest.depositTokens.selector,
                P1000,
                uint64(block.timestamp),
                IBorrowing.BorrowDepositParams(IOptions.StrikePrice.TEN, 110000, uint256(50622665), IBorrowing.AssetName.ETH, uint256(3 ether))
            )
        );
        oracle.setEthPrice18(900e18);
    }

    function withdrawOneAt900() external payable returns (uint256 got) {
        uint256 before = A.usda.balanceOf(address(this));
        A.cds.withdraw{value: _feeA(IGlobalVariables.FunctionToDo(2), 400000)}(1, P900, 0, 0, "0x");
        got = A.usda.balanceOf(address(this)) - before;
    }

    function withdrawTwoAt900() external payable returns (uint256 got) {
        uint256 fee = _feeA(IGlobalVariables.FunctionToDo(2), 400000);
        uint256 before = A.usda.balanceOf(address(cds2));
        cds2.exec{value: fee}(address(A.cds), fee, abi.encodeWithSelector(CDSTest.withdraw.selector, uint64(1), P900, uint256(0), uint256(0), bytes("0x")));
        got = A.usda.balanceOf(address(cds2)) - before;
    }

    // No borrower, price unchanged: depositor 1 and then depositor 2 withdraw.
    function withdrawOne() external payable returns (uint256 got) {
        uint256 before = A.usda.balanceOf(address(this));
        A.cds.withdraw{value: _feeA(IGlobalVariables.FunctionToDo(2), 400000)}(1, P1000, 0, 0, "0x");
        got = A.usda.balanceOf(address(this)) - before;
    }

    function withdrawTwo() external payable returns (uint256 got) {
        uint256 fee = _feeA(IGlobalVariables.FunctionToDo(2), 400000);
        uint256 before = A.usda.balanceOf(address(cds2));
        cds2.exec{value: fee}(address(A.cds), fee, abi.encodeWithSelector(CDSTest.withdraw.selector, uint64(1), P1000, uint256(0), uint256(0), bytes("0x")));
        got = A.usda.balanceOf(address(cds2)) - before;
    }
}

/// H-12 (45465) patch: CDS.withdraw now takes the depositor's loss out of
/// totalCdsDepositedAmount (and the omnichain / with-option-fees aggregates) as well, so
/// a lossy withdrawal lowers them by the whole deposit, not by the loss-adjusted value.
/// The loss is kept as a reserve that pays the borrower's downside first when
/// CDS.updateDownsideProtected records it, so that downside is not deducted twice.
contract Patch45465Test is Test {
    string constant ORIGINAL = "test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when.sol:Exploit";
    string constant PATCHED = "patch/src/test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when.sol:Exploit";
    string constant FLOW = "test/45465-h-12-total-cds-deposited-amount-is-incorrectly-modified-when_patch.sol:PatchedFlow";

    function setUp() public {
        vm.deal(address(this), 1000 ether);
        // The linked libraries live at fixed addresses (foundry.toml `libraries`); the
        // Playground pre-deploys them, here they are etched as in AutonomintBase.
        vm.etch(0x0000000000000000000000000000000000000cD5, vm.getDeployedCode("CDSLib.sol:CDSLib"));
        vm.etch(0x0000000000000000000000000000000000000B0b, vm.getDeployedCode("BorrowLib.sol:BorrowLib"));
    }

    // Control: the Playground exploit on the ORIGINAL code. Depositor 1 takes a loss and
    // the aggregate stays above the 6,000 USDT the only remaining depositor owns.
    function test_vulnerable_aggregateOvercounted() public {
        IExploit45465 ex = IExploit45465(deployCode(ORIGINAL));
        ex.run{value: 40 ether}();
        console.log("vulnerable: depositor 1 received (USDa):", ex.got());
        console.log("vulnerable: totalCdsDepositedAmount after:", ex.aggregateAfter());
        assertLt(ex.got(), 4000e6);
        assertGt(ex.aggregateAfter(), 6000e6, "original code over-counts the aggregate");
    }

    // The same exploit contract and call against the PATCHED CDS: the run's own check
    // `require(aggregateAfter > 6000e6, "aggregate not corrupted")` now fails.
    function test_patched_exploitBlocked() public {
        IExploit45465 ex = IExploit45465(deployCode(PATCHED));
        vm.expectRevert(bytes("aggregate not corrupted"));
        ex.run{value: 40 ether}();
        // Nothing of the run persists: the pool aggregate is untouched.
        assertEq(ICds45465(ex.cdsA()).totalCdsDepositedAmount(), 0);
        assertEq(ex.aggregateAfter(), 0);
    }

    // The exploit's steps on the patched code, without its final check: the depositor is
    // paid exactly what the original code paid, and every aggregate equals the 6,000 USDT
    // still deposited.
    function test_patched_lossyWithdrawLeavesExactAggregate() public {
        IExploit45465 ex = IExploit45465(deployCode(ORIGINAL));
        ex.run{value: 40 ether}();

        PatchedFlow f = PatchedFlow(payable(deployCode(FLOW)));
        f.twoDeposits{value: 1 ether}();
        uint256 got = f.borrowDropAndWithdraw{value: 20 ether}();
        uint256 agg = ICds45465(f.cds()).totalCdsDepositedAmount();
        (uint256 omniTotal, uint256 omniWithFees) = f.omniTotals();
        console.log("patched: depositor 1 received (USDa):", got);
        console.log("patched: totalCdsDepositedAmount after:", agg);
        console.log("patched: omnichain totalCdsDepositedAmount after:", omniTotal);
        console.log("patched: omnichain totalCdsDepositedAmountWithOptionFees after:", omniWithFees);

        assertEq(got, ex.got(), "payout to the withdrawing depositor is unchanged by the fix");
        assertLt(got, 4000e6);
        assertEq(agg, 6000e6, "aggregate == the remaining deposit");
        assertEq(omniTotal, 6000e6, "omnichain aggregate == the remaining deposit");
        assertGe(omniWithFees, omniTotal);
    }

    // Honest flow without a price move: both depositors withdraw, each is paid back, and
    // the aggregate returns to exactly zero.
    function test_patched_depositorsExitAndAggregateReturnsToZero() public {
        PatchedFlow f = PatchedFlow(payable(deployCode(FLOW)));
        f.twoDeposits{value: 1 ether}();
        assertEq(ICds45465(f.cds()).totalCdsDepositedAmount(), 10000e6);

        uint256 got1 = f.withdrawOne{value: 1 ether}();
        assertEq(ICds45465(f.cds()).totalCdsDepositedAmount(), 6000e6);
        uint256 got2 = f.withdrawTwo{value: 1 ether}();
        (uint256 omniTotal, ) = f.omniTotals();
        console.log("patched: depositor 1 / depositor 2 received (USDa):", got1, got2);

        assertApproxEqAbs(got1, 4000e6, 1);
        assertApproxEqAbs(got2, 6000e6, 1);
        assertEq(ICds45465(f.cds()).totalCdsDepositedAmount(), 0);
        assertEq(omniTotal, 0);
    }

    // The case a plain "subtract the whole deposit" change would break: after the lossy
    // withdrawal the borrower withdraws at 900 and the CDS covers its 300 USDa downside,
    // which the protocol later deducts from the aggregates. Depositor 1's 120 loss (already
    // taken out of the aggregate) pays its share first, so only 180 is left pending, and the
    // pool net of pending downside is the same on this chain and in the omnichain data.
    function test_patched_downsideAfterLossyWithdrawUsesTheReserve() public {
        PatchedFlow f = PatchedFlow(payable(deployCode(FLOW)));
        f.twoDeposits{value: 1 ether}();
        f.borrowDropAndWithdraw{value: 20 ether}();
        assertEq(ICds45465(f.cds()).totalCdsDepositedAmount(), 6000e6);

        f.borrowerWithdraw{value: 5 ether}();
        uint256 localNet = ICds45465(f.cds()).getTotalCdsDepositedAmount();
        uint256 omniNet = f.omniNet();
        console.log("patched: after the borrower's 300 downside, net pool here / omnichain:", localNet, omniNet);

        assertApproxEqAbs(localNet, 5820e6, 1, "6,000 deposited - (300 downside - 120 reserve)");
        assertEq(omniNet, localNet, "omnichain view agrees with this chain");
    }

    // Downside recorded BEFORE the CDS depositors leave (the order the original code
    // already got right): each loss is charged against the recorded downside instead of
    // being deducted again, so both depositors withdraw and every aggregate ends at zero.
    function test_patched_downsideBeforeWithdrawalsStillAddsUp() public {
        PatchedFlow f = PatchedFlow(payable(deployCode(FLOW)));
        f.twoDeposits{value: 1 ether}();
        f.borrowAndDrop{value: 20 ether}();
        f.borrowerWithdraw{value: 5 ether}();
        uint256 got1 = f.withdrawOneAt900{value: 1 ether}();
        uint256 got2 = f.withdrawTwoAt900{value: 1 ether}();
        (uint256 omniTotal, ) = f.omniTotals();
        uint256 agg = ICds45465(f.cds()).totalCdsDepositedAmount();
        console.log("patched: depositor 1 / depositor 2 received (USDa):", got1, got2);
        console.log("patched: totalCdsDepositedAmount / omnichain after both exits:", agg, omniTotal);

        assertLt(got1, 4000e6 + 100e6);
        assertLt(got2, 6000e6 + 150e6);
        assertLe(agg, 2, "aggregate back to zero (wei dust)");
        assertLe(omniTotal, 2, "omnichain aggregate back to zero (wei dust)");
    }
}
