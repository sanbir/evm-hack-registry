// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FlashLoans.flashLoan
// samples prevBalance after the principal transfer, the fix AladdinDAO shipped
// in pull request 17. Everything else is byte-for-byte the vulnerable file,
// including FixedFlashLoans and the Exploit and the run it performs.
import "../patch/src/test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a.sol";

/// @dev Returns only the fee, not the principal, so the patched check still rejects it.
contract ShortPayer {
    Token public immutable token;
    bytes32 public constant CALLBACK = keccak256("ERC3156FlashBorrower.onFlashLoan");

    constructor(Token t) {
        token = t;
    }

    function onFlashLoan(address, address, uint256, uint256 fee, bytes calldata) external returns (bytes32) {
        require(token.transfer(msg.sender, fee), "fee only");
        return CALLBACK;
    }
}

// Patch verification for finding 61789 (flashLoan measures repayment against the pre-loan balance).
// The control (an honest repayment reverts on the original code) is the PoC's own test,
// test/61789-flashloan-functionality-is-blocked-openzeppelin-none-fx-v2-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61789PatchTest is Test {
    address internal constant TREASURY = 0x2222222222222222222222222222222222222222;

    /// Same run, patched lender: the honest repayment succeeds, so the run's own
    /// check that the loan reverted fails. Replaying the same steps, the borrower
    /// keeps 1000 fxUSD, the desk is paid, the treasury holds 100, and the pool
    /// still holds its 1000000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        ArbDesk desk = e.desk();
        FlashLoans pool = e.pool();
        Borrower borrower = e.borrower();

        vm.expectRevert(bytes("loan should revert"));
        e.run();

        // The run was rolled back: nothing minted, no loan settled.
        assertEq(token.balanceOf(address(pool)), 0, "pool empty after the rollback");
        assertEq(token.balanceOf(address(borrower)), 0, "borrower empty after the rollback");
        assertEq(token.balanceOf(address(desk)), 0, "desk empty after the rollback");
        assertEq(token.balanceOf(TREASURY), 0, "treasury empty after the rollback");

        // The same steps the run performs, on the same patched contracts.
        vm.startPrank(address(e));
        token.mint(address(pool), e.POOL());
        token.mint(address(desk), e.ARB());
        token.mint(address(borrower), e.FEE());
        bool ok = pool.flashLoan(address(borrower), e.AMOUNT(), bytes(""));
        vm.stopPrank();

        assertTrue(ok, "patched loan succeeds");
        assertEq(token.balanceOf(address(borrower)), e.ARB(), "borrower kept the 1000 arb");
        assertEq(token.balanceOf(address(desk)), 0, "desk paid");
        assertEq(token.balanceOf(TREASURY), e.FEE(), "treasury collected 100");
        assertEq(token.balanceOf(address(pool)), e.POOL(), "principal back");
        console2.log("patched: borrower", token.balanceOf(address(borrower)));
        console2.log("patched: desk", token.balanceOf(address(desk)));
        console2.log("patched: treasury", token.balanceOf(TREASURY));
        console2.log("patched: pool", token.balanceOf(address(pool)));
    }

    /// An honest borrower can still flash: principal plus fee is accepted, the fee
    /// goes to the treasury, and a repayment of only the fee still reverts.
    function test_patched_honestRepaymentSucceeds() public {
        Token token = new Token();
        ArbDesk desk = new ArbDesk(token);
        FlashLoans pool = new FlashLoans(token, TREASURY);
        Borrower borrower = new Borrower(token, desk, address(pool), 1000 ether);

        token.mint(address(pool), 1_000_000 ether);
        token.mint(address(desk), 1000 ether);
        token.mint(address(borrower), 100 ether);

        assertEq(pool.flashFee(address(token), 100_000 ether), 100 ether, "fee is 0.1%");
        assertTrue(pool.flashLoan(address(borrower), 100_000 ether, bytes("")), "loan returns true");
        assertEq(token.balanceOf(address(borrower)), 1000 ether, "kept arb");
        assertEq(token.balanceOf(address(desk)), 0, "desk paid");
        assertEq(token.balanceOf(TREASURY), 100 ether, "fee collected");
        assertEq(token.balanceOf(address(pool)), 1_000_000 ether, "principal back");

        ShortPayer shortPayer = new ShortPayer(token);
        token.mint(address(shortPayer), 100 ether);
        vm.expectRevert(bytes("ErrorInsufficientFlashLoanReturn"));
        pool.flashLoan(address(shortPayer), 100_000 ether, bytes(""));
        assertEq(token.balanceOf(address(pool)), 1_000_000 ether, "short repayment rolled back");
        assertEq(token.balanceOf(TREASURY), 100 ether, "no second fee");
    }
}
