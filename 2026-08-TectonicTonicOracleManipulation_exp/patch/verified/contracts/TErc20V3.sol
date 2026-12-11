pragma solidity ^0.5.16;

import "./TErc20V2.sol";

/**
 * @title Tectonic's TErc20 Contract v3
 * @notice TTokens which wrap an EIP-20 underlying
 * @author Tectonic
 */
contract TErc20V3 is TErc20V2 {

    function tERC20Version() external pure returns (uint8) {
        return 3;
    }

    /**
     * Only DeferLiquidityCheckAdapter can access
     */
    modifier onlyDeferLiquidityCheckAdapter() {
        require(msg.sender == deferLiquidityCheckAdapterAddress, "DeferLiquidityCheckAdapter only");
        _;
    }

    function setDeferLiquidityCheckAdapter(address _deferLiquidityCheckAdapterAddress) external {
        // Check caller is admin
        require(msg.sender == admin, "admin only");

        deferLiquidityCheckAdapterAddress = _deferLiquidityCheckAdapterAddress;
    }

    /**
      * @notice Sender borrows assets from the protocol to their own address
      * @param borrowAmount The amount of the underlying asset to borrow
      * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
      */
    function borrow(uint borrowAmount) external returns (uint) {
        return borrowInternal(msg.sender, msg.sender, borrowAmount);
    }

    /**
      * @notice borrows assets for a address
      * @dev This method can only be accessed by DeferLiquidityCheckAdapter
      * @param borrower the borrower, borrower is in debt for this borrow
      * @param receiver the receiver, borrowed assets are sent to receiver
      * @param borrowAmount The amount of the underlying asset to borrow
      * @return uint 0=success, otherwise a failure (see ErrorReporter.sol for details)
      */
    function borrowOnBehalf(address payable borrower, address payable receiver, uint borrowAmount) external onlyDeferLiquidityCheckAdapter returns (uint) {
        return borrowInternal(borrower, receiver, borrowAmount);
    }
}
