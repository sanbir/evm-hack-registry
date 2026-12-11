// SPDX-License-Identifier: MIT
pragma solidity ^0.6.12;

import "@openzeppelin/contracts-upgradeable/math/SafeMathUpgradeable.sol";

import "./AggregatorModelV2.sol";

import "./interface/ICurve.sol";
import "./interface/IDForceLending.sol";

contract LPCurveBaseAggregatorModel is AggregatorModelV2 {
    using SafeMathUpgradeable for uint256;

    uint8 internal constant doubleDecimals = 36;
    IiToken internal constant ETH =
        IiToken(0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE);
    IiToken internal immutable iETH;

    constructor(IiToken _iETH) public {
        iETH = _iETH;
    }

    /**
     * @notice Reads the current answer from aggregator delegated to.
     * @param _assetPrice:The price of the asset aggregator (scaled by decimals), zero under unexpected case.
     * @param _decimals:Asset price decimals
     */
    function getAssetPrice(address _asset)
        external
        virtual
        override
        returns (uint256 _assetPrice, uint8 _decimals)
    {
        IiToken _iToken = IiToken(_asset);
        _assetPrice = _getPrice(
            _iToken.controller().priceOracle(),
            ILPCurve(_iToken.underlying())
        );
        _decimals = _iToken.decimals();
        _decimals = doubleDecimals > _decimals ? doubleDecimals - _decimals : 0;
    }

    /**
     * @notice the version number representing the type of aggregator the proxy points to.
     * @return The aggregator version is uint256(-1).
     */
    function version() external view virtual override returns (uint256) {
        return uint256(-1);
    }

    /**
     * @notice Retrieves price of an asset.
     * @dev Get price for an asset.
     * @param _priceOracle address of priceOracle to get asset price.
     * @param _lpCurve Asset for which to get the price.
     * @return The price of the asset (scaled by decimals), zero under unexpected case.
     */
    function getLpTokenPrice(IPriceOracle _priceOracle, ILPCurve _lpCurve)
        external
        virtual
        returns (uint256)
    {
        return _getPrice(_priceOracle, _lpCurve);
    }

    /**
     * @notice Retrieves price of an asset.
     * @dev Get price for an asset.
     * @param _priceOracle address of priceOracle to get asset price.
     * @param _lpCurve LP asset for which to get the price.
     * @return The price of the asset (scaled by decimals), zero under unexpected case.
     */
    function _getPrice(IPriceOracle _priceOracle, ILPCurve _lpCurve)
        internal
        virtual
        returns (uint256)
    {
        ICurvePool _pool = ICurvePool(_lpCurve.minter());
        IiToken _coin = IiToken(_pool.coins(0));
        if (_coin == ETH) _coin = iETH;

        // Read-only reentrancy guard: get_virtual_price() is only consistent while
        // the pool's @nonreentrant('lock') is free. dForce reads prices through
        // STATICCALL, so probe a locked function by STATICCALL: with the lock free
        // it reaches the lock write, which a static call forbids, and burns all the
        // probe's gas; with the lock held it reverts at the lock check and does not.
        uint256 _gasBefore = gasleft();
        (bool _ok, ) = address(_pool).staticcall{gas: 10000}(
            abi.encodeWithSignature("remove_liquidity(uint256,uint256[2])", 0, [uint256(0), 0])
        );
        require(!_ok && _gasBefore - gasleft() >= 10000, "LPCurve: pool is locked");

        return
            _priceOracle.getUnderlyingPrice(_coin).mul(
                _pool.get_virtual_price()
            ) / 10**uint256(doubleDecimals).sub(uint256(_coin.decimals()));
    }
}
