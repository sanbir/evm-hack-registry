// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import {IOracle} from "../core/IOracle.sol";
import {IERC20} from "../utils/IERC20.sol";
import {IVault} from "./IVault.sol";
import {IPool} from "./IPool.sol";
import {FixedPoint} from "./library/FixedPoint.sol";

/**
    @title Balancer LP Oracle for weighted pool
    @notice Oracle for weighted balancer pool tokens
    https://dev.balancer.fi/references/lp-tokens/valuing
*/
contract WeightedBalancerLPOracle is IOracle {
    using FixedPoint for uint;

    /* -------------------------------------------------------------------------- */
    /*                              STORAGE VARIABLES                             */
    /* -------------------------------------------------------------------------- */

    /// @notice Balancer vault
    IVault immutable vault;

    /// @notice Oracle Facade
    IOracle immutable oracleFacade;

    /* -------------------------------------------------------------------------- */
    /*                                 CONSTRUCTOR                                */
    /* -------------------------------------------------------------------------- */

    /**
        @notice Contract constructor
        @param _oracle Oracle Facade
        @param _vault Balance Vault
    */
    constructor(IOracle _oracle, IVault _vault) {
        vault = _vault;
        oracleFacade = _oracle;
    }

    /// @inheritdoc IOracle
    function getPrice(address token) external view returns (uint) {
        checkReentrancy();
        (
            address[] memory poolTokens,
            uint256[] memory balances,
        ) = vault.getPoolTokens(IPool(token).getPoolId());

        uint256[] memory weights = IPool(token).getNormalizedWeights();

        uint length = weights.length;
        uint temp = 1e18;
        uint invariant = 1e18;
        for(uint i; i < length; i++) {
            temp = temp.mulDown(
                (oracleFacade.getPrice(poolTokens[i]).divDown(weights[i]))
                .powDown(weights[i])
            );
            invariant = invariant.mulDown(
                (balances[i] * 10 ** (18 - IERC20(poolTokens[i]).decimals()))
                .powDown(weights[i])
            );
        }
        return invariant
            .mulDown(temp)
            .divDown(IPool(token).totalSupply());
    }

    /// @dev Reverts if called while the Balancer Vault is in the middle of an operation
    /// (e.g. from a callback fired during exitPool), when pool balances and BPT supply
    /// are out of sync. manageUserBalance() with no ops trips the Vault's reentrancy
    /// guard; it is staticcalled so getPrice() stays view. Outside a Vault operation the
    /// call fails without revert data (state write in a static context); inside one, the
    /// guard reverts first with BAL#400.
    function checkReentrancy() internal view {
        (, bytes memory revertData) = address(vault).staticcall{gas: 10_000}(
            abi.encodeWithSignature("manageUserBalance((uint8,address,uint256,address,address)[])", 0)
        );
        require(
            keccak256(revertData) != keccak256(abi.encodeWithSignature("Error(string)", "BAL#400")),
            "BAL#400"
        );
    }
}