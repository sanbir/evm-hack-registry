pragma solidity ^0.5.16;

import "./TErc20V1.sol";

/**
 * @title Tectonic's TErc20 Contract V2
 * @notice TTokens which wrap an EIP-20 underlying
 * @author Tectonic
 */
contract TErc20V2 is TErc20V1 {

    function tERC20Version() external pure returns (uint8) {
        return 2;
    }

    /**
     * @notice Sender repays their own borrow
     * @param repayAmount The amount to repay
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function repayBorrow(uint repayAmount) external returns (uint) {
        (uint err,) = repayBorrowInternal(repayAmount, false);
        return err;
    }

    /**
     * @notice Sender repays their own borrow with tToken
     * @param repayAmount The amount to repay
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function repayBorrowWithTToken(uint repayAmount) external returns (uint) {
        (uint err,) = repayBorrowInternal(repayAmount, true);
        return err;
    }

    /**
     * @notice Sender repays a borrow belonging to borrower
     * @param borrower the account with the debt being payed off
     * @param repayAmount The amount to repay
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function repayBorrowBehalf(address borrower, uint repayAmount) external returns (uint) {
        (uint err,) = repayBorrowBehalfInternal(borrower, repayAmount, false);
        return err;
    }

    /**
     * @notice Sender repays a borrow belonging to borrower
     * @param borrower the account with the debt being payed off
     * @param repayAmount The amount to repay
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function repayBorrowBehalfWithTToken(address borrower, uint repayAmount) external returns (uint) {
        (uint err,) = repayBorrowBehalfInternal(borrower, repayAmount, true);
        return err;
    }
}
