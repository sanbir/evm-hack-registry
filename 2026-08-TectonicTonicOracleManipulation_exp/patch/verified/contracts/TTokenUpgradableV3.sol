pragma solidity ^0.5.16;

import "./TTokenUpgradableV2.sol";

/**
 * @title Tectonic's TToken Upgradable Contract for TERC20 contracts V3
 * @notice Abstract base for TTokens
 * @author Tectonic
 */
contract TTokenUpgradableV3 is TTokenUpgradableV2 {
    uint8 public constant XTONIC_BOOST_TYPE_SUPPLY = 0;
    uint8 public constant XTONIC_BOOST_TYPE_BORROW = 1;

    function updateXTonicBoostAmount(address tToken, address user, uint8 boostType) internal;

    /**
     * @notice Sender supplies assets into the market and receives tTokens in exchange
     * @dev Accrues interest whether or not the operation succeeds, unless reverted
     * @param mintAmount The amount of the underlying asset to supply
     * @return (uint, uint) An error code (0=success, otherwise a failure, see ErrorReporter.sol), and the actual mint amount.
     */
    function mintInternal(uint mintAmount) internal nonReentrant returns (uint, uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted borrow failed
            return (fail(Error(error), FailureInfo.MINT_ACCRUE_INTEREST_FAILED), 0);
        }
        // mintFresh emits the actual Mint event if successful and logs on errors, so we don't need to
        (uint mintError, uint actualMintAmount) = mintFresh(msg.sender, mintAmount);

        if (mintError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return (mintError, actualMintAmount);
    }

    /**
     * @notice Sender redeems tTokens in exchange for the underlying asset
     * @dev Accrues interest whether or not the operation succeeds, unless reverted
     * @param redeemTokens The number of tTokens to redeem into underlying
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function redeemInternal(uint redeemTokens) internal nonReentrant returns (uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted redeem failed
            return fail(Error(error), FailureInfo.REDEEM_ACCRUE_INTEREST_FAILED);
        }
        // redeemFresh emits redeem-specific logs on errors, so we don't need to
        uint redeemError = redeemFresh(msg.sender, redeemTokens, 0);

        if (redeemError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return redeemError;
    }

    /**
     * @notice Sender redeems tTokens in exchange for a specified amount of underlying asset
     * @dev Accrues interest whether or not the operation succeeds, unless reverted
     * @param redeemAmount The amount of underlying to receive from redeeming tTokens
     * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
     */
    function redeemUnderlyingInternal(uint redeemAmount) internal nonReentrant returns (uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted redeem failed
            return fail(Error(error), FailureInfo.REDEEM_ACCRUE_INTEREST_FAILED);
        }

        // redeemFresh emits redeem-specific logs on errors, so we don't need to
        uint redeemError = redeemFresh(msg.sender, 0, redeemAmount);

        if (redeemError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return redeemError;
    }

    /**
     * @notice The sender liquidates the borrowers collateral.
     *  The collateral seized is transferred to the liquidator.
     * @param borrower The borrower of this tToken to be liquidated
     * @param tTokenCollateral The market in which to seize collateral from the borrower
     * @param repayAmount The amount of the underlying borrowed asset to repay
     * @return (uint, uint) An error code (0=success, otherwise a failure, see ErrorReporter.sol), and the actual repayment amount.
     */
    function liquidateBorrowInternal(address borrower, uint repayAmount, TTokenInterface tTokenCollateral) internal nonReentrant returns (uint, uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted liquidation failed
            return (fail(Error(error), FailureInfo.LIQUIDATE_ACCRUE_BORROW_INTEREST_FAILED), 0);
        }

        error = tTokenCollateral.accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted liquidation failed
            return (fail(Error(error), FailureInfo.LIQUIDATE_ACCRUE_COLLATERAL_INTEREST_FAILED), 0);
        }

        // liquidateBorrowFresh emits borrow-specific logs on errors, so we don't need to
        (uint liquidateBorrowError, uint actualRepayAmount) = liquidateBorrowFresh(msg.sender, borrower, repayAmount, tTokenCollateral);

        if (liquidateBorrowError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), borrower, XTONIC_BOOST_TYPE_BORROW);
            updateXTonicBoostAmount(address(tTokenCollateral), borrower, XTONIC_BOOST_TYPE_SUPPLY);
            updateXTonicBoostAmount(address(tTokenCollateral), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return (liquidateBorrowError, actualRepayAmount);
    }

    /**
     * @notice Transfer `amount` tokens from `msg.sender` to `dst`
     * @param dst The address of the destination account
     * @param amount The number of tokens to transfer
     * @return Whether or not the transfer succeeded
     */
    function transfer(address dst, uint256 amount) external nonReentrant returns (bool) {
        uint error = transferTokens(msg.sender, msg.sender, dst, amount);

        if (error == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
            updateXTonicBoostAmount(address(this), dst, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return error == uint(Error.NO_ERROR);
    }

    /**
     * @notice Transfer `amount` tokens from `src` to `dst`
     * @param src The address of the source account
     * @param dst The address of the destination account
     * @param amount The number of tokens to transfer
     * @return Whether or not the transfer succeeded
     */
    function transferFrom(address src, address dst, uint256 amount) external nonReentrant returns (bool) {
        uint error =  transferTokens(msg.sender, src, dst, amount);

        if (error == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), src, XTONIC_BOOST_TYPE_SUPPLY);
            updateXTonicBoostAmount(address(this), dst, XTONIC_BOOST_TYPE_SUPPLY);
        }

        return error == uint(Error.NO_ERROR);
    }

    /**
      * @notice User borrows assets from the protocol to their own address
      * @param user Address of borrower
      * @param receiver Address of receiver, borrowed assets are sent to receiver
      * @param borrowAmount The amount of the underlying asset to borrow
      * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
      */
    function borrowInternal(address payable user, address payable receiver, uint borrowAmount) internal nonReentrant returns (uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted borrow failed
            return fail(Error(error), FailureInfo.BORROW_ACCRUE_INTEREST_FAILED);
        }
        // borrowFresh emits borrow-specific logs on errors, so we don't need to
        uint borrowError = borrowFresh(user, receiver, borrowAmount);

        if (borrowError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            updateXTonicBoostAmount(address(this), user, XTONIC_BOOST_TYPE_BORROW);
        }

        return borrowError;
    }

    /**
     * @notice Sender repays their own borrow
     * @param repayAmount The amount to repay
     * @param repayWithTToken if repay with tToken, this is for feature collateral repay within the same market
     * @return (uint, uint) An error code (0=success, otherwise a failure, see ErrorReporter.sol), and the actual repayment amount.
     */
    function repayBorrowInternal(uint repayAmount, bool repayWithTToken) internal nonReentrant returns (uint, uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted borrow failed
            return (fail(Error(error), FailureInfo.REPAY_BORROW_ACCRUE_INTEREST_FAILED), 0);
        }

        // repayBorrowFresh emits repay-borrow-specific logs on errors, so we don't need to
        (uint repayError, uint actualRepayAmount) = repayBorrowFresh(msg.sender, msg.sender, repayAmount, repayWithTToken);

        if (repayError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            if (repayWithTToken) {
                updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
            }
            updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_BORROW);
        }

        return (repayError, actualRepayAmount);
    }

    /**
     * @notice Sender repays a borrow belonging to borrower
     * @param borrower the account with the debt being payed off
     * @param repayAmount The amount to repay
     * @param repayWithTToken if repay with tToken, this is for feature collateral repay within the same market
     * @return (uint, uint) An error code (0=success, otherwise a failure, see ErrorReporter.sol), and the actual repayment amount.
     */
    function repayBorrowBehalfInternal(address borrower, uint repayAmount, bool repayWithTToken) internal nonReentrant returns (uint, uint) {
        uint error = accrueInterest();
        if (error != uint(Error.NO_ERROR)) {
            // accrueInterest emits logs on errors, but we still want to log the fact that an attempted borrow failed
            return (fail(Error(error), FailureInfo.REPAY_BEHALF_ACCRUE_INTEREST_FAILED), 0);
        }

        // repayBorrowFresh emits repay-borrow-specific logs on errors, so we don't need to
        (uint repayError, uint actualRepayAmount) = repayBorrowFresh(msg.sender, borrower, repayAmount, repayWithTToken);

        if (repayError == uint(Error.NO_ERROR)) {
            // hook to update user's xTonic boost
            if (repayWithTToken) {
                updateXTonicBoostAmount(address(this), msg.sender, XTONIC_BOOST_TYPE_SUPPLY);
            }
            updateXTonicBoostAmount(address(this), borrower, XTONIC_BOOST_TYPE_BORROW);
        }

        return (repayError, actualRepayAmount);
    }

}
