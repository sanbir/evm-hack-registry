pragma solidity ^0.5.16;

import "../AccessControl/Ownable.sol";
import "./AggregatorV3Interface.sol";
import "../PriceOracle.sol";
import "../TToken.sol";
import "../TErc20.sol";
import "../ExponentialNoError.sol";
import "../Interfaces/EIP20Interface.sol";

/**
  * @title Tectonic Oracle Adadpter
  * @author Tectonic
  * @notice Enable Tectonic Protocol to talk with CronosOracle interface
  */

contract TectonicOracleAdapter is PriceOracle, Ownable, ExponentialNoError {

  /// @notice Address of the tUSDC contract, which has a constant price
  mapping(address => bool) dollarAlikeTokens;

  mapping(address => AggregatorV3Interface) public tTokenToOracle;

  address tEtherAddress;

  constructor(address[] memory initialDollarAlikeTokens) public {
    for (uint i = 0; i < initialDollarAlikeTokens.length; i++) {
      addDollarAlikeToken(initialDollarAlikeTokens[i]);
    }
  }

  function addDollarAlikeToken(address _tTokenAddress) onlyOwner public {
    dollarAlikeTokens[_tTokenAddress] = true;
  }

  function removeDollarAlikeToken(address _tTokenAddress) onlyOwner public {
    dollarAlikeTokens[_tTokenAddress] = false;
  }

  function setTEtherAddress(address _tEtherAddress) onlyOwner public {
    tEtherAddress = _tEtherAddress;
  }

  function registerOracle(address _tTokenAddress, AggregatorV3Interface _oracleAddress) onlyOwner public {

    require(_oracleAddress.decimals() != 0, "Oracle returns 0 decimals");
    (uint80 roundId, int256 answer,,,) = _oracleAddress.latestRoundData();
    require(roundId != 0 && answer != 0, "Oracle returns incorrect data from latestRoundData()");

    // Overwrite if already registered. No need to perform null-check;
    tTokenToOracle[_tTokenAddress] = _oracleAddress;
  }

  function unregisterOracle(address _tTokenAddress) onlyOwner public {
    tTokenToOracle[_tTokenAddress] = AggregatorV3Interface(0x0);
  }

  /**
    * @notice Get the underlying price of a tToken asset
    * @param tToken The tToken to get the underlying price of
    * @return The underlying asset price mantissa (scaled by 1e18).
    *  Zero means the price is unavailable.
    */
  function getUnderlyingPrice(TToken tToken) external view returns (uint) {

    address tTokenAddress = address(tToken);

    // Check if tToken is a stablecoin
    if (dollarAlikeTokens[tTokenAddress]) {
      return getUnderlyingPriceForStablecoin(tToken);
    }

    // Check if registered with oracle address
    require(address(tTokenToOracle[address(tToken)]) != address(0x0), "Underlying token is not registered in oracle adapter");

    uint underlyingDecimal;

    // Check if tToken is tEther
    if (tTokenAddress == tEtherAddress) {
      underlyingDecimal = 18;
    }
    else {
      underlyingDecimal = EIP20Interface(TErc20(tTokenAddress).underlying()).decimals();
    }

    // Get Price from oracle
    // TODO: Consider oracle exception?
    uint8 oracleDecimal = tTokenToOracle[tTokenAddress].decimals();
    (,int256 answer,,,) = tTokenToOracle[tTokenAddress].latestRoundData();
    // Circuit breaker: reject an answer above the market's price ceiling (0 = no ceiling set)
    uint maxAnswer = maxOracleAnswer[tTokenAddress];
    require(maxAnswer == 0 || uint256(answer) <= maxAnswer, "Oracle answer above circuit breaker");

    // Return the result in 36 decimals (required by tectonic)
    uint deltaDecimals = 36 - oracleDecimal - underlyingDecimal;
    require(deltaDecimals >= 0, "Error decimals data");
    return mul_(uint256(answer), 10 ** deltaDecimals);

  }

  /**
    * @notice Get the underlying price of a tToken asset which is a stablecoin like USDC/USDT
    * @param tToken The tToken to get the underlying price of
    * @return The underlying asset price mantissa (scaled by 1e18).
    *  Zero means the price is unavailable.
    */
  function getUnderlyingPriceForStablecoin(TToken tToken) internal view returns (uint) {

    address tTokenAddress = address(tToken);
    uint underlyingDecimal = EIP20Interface(TErc20(tTokenAddress).underlying()).decimals();
    require(underlyingDecimal <= 36, "Error decimals data");

    // Always return 1 for stablecoins, but decimals depends on token standard.
    // e.g. USDC / USDT has 6 decimal, we will return 10e30
    //      TUSD has 18 decimal, we will return 10e18
    return 10 ** (36 - underlyingDecimal);

  }

  /// @notice Highest feed answer (in the feed's own decimals) accepted per tToken; 0 = no ceiling.
  /// Declared last so it takes the next free storage slot (4); existing slots are unchanged.
  mapping(address => uint) public maxOracleAnswer;

  function setMaxOracleAnswer(address _tTokenAddress, uint _maxAnswer) onlyOwner public {
    maxOracleAnswer[_tTokenAddress] = _maxAnswer;
  }

    
}
