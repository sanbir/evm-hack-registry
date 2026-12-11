pragma solidity ^0.5.16;

import "./TTokenUpgradableV3.sol";

/**
 * @title Tectonic's TToken Upgradable Contract for TERC20 contracts
 * @notice Abstract base for TTokens
 * @author Tectonic
 * @dev This contract doesnt work for TEther.sol, because TEther is not upgradable
 */
contract TTokenUpgradable is TTokenUpgradableV3 {}
