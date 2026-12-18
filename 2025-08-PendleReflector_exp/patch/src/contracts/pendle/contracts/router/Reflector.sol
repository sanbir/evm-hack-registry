// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.17;

import "../interfaces/IPAllActionV3.sol";
import "../interfaces/IPReflector.sol";
import "../interfaces/IPMarket.sol";
import "../interfaces/IStandardizedYield.sol";
import "../core/libraries/TokenHelper.sol";

contract Reflector is TokenHelper, IPReflector {
    using SafeERC20 for IERC20;

    mapping(address => bool) internal approved;
    address internal constant ROUTER = 0x888888888889758F76e7103c6CbF23ABbF58F946;

    receive() external payable {}

    function reflect(bytes calldata inputData) external returns (bytes memory result) {
        (uint256 value, bytes memory newCalldata) = _getNewCalldata(inputData);
        bool success;

        (success, result) = ROUTER.call{value: value}(newCalldata);
        if (!success) {
            assembly {
                // We use Yul's revert() to bubble up errors from the target contract.
                revert(add(32, result), mload(result))
            }
        }
    }

    function _getNewCalldata(bytes calldata inputData) internal returns (uint256 value, bytes memory newCalldata) {
        bytes4 selector = bytes4(inputData[:4]);
        bytes calldata data = inputData[4:];

        if (
            selector == IPActionAddRemoveLiqV3.addLiquiditySingleToken.selector ||
            selector == IPActionSwapPTV3.swapExactTokenForPt.selector ||
            selector == IPActionSwapYTV3.swapExactTokenForYt.selector
        ) {
            (
                address v1,
                address v2,
                uint256 v3,
                ApproxParams memory v4,
                TokenInput memory v5,
                LimitOrderData memory v6
            ) = abi.decode(data, (address, address, uint256, ApproxParams, TokenInput, LimitOrderData));

            _requireMarketTokenInput(v2, v5);
            value = _scaleTokenInputAndGetValue(v5);
            newCalldata = abi.encodeWithSelector(selector, v1, v2, v3, v4, v5, v6);
        } else if (selector == IPActionAddRemoveLiqV3.addLiquiditySingleTokenKeepYt.selector) {
            (address v1, address v2, uint256 v3, uint256 v4, TokenInput memory v5) = abi.decode(
                data,
                (address, address, uint256, uint256, TokenInput)
            );

            _requireMarketTokenInput(v2, v5);
            value = _scaleTokenInputAndGetValue(v5);
            newCalldata = abi.encodeWithSelector(selector, v1, v2, v3, v4, v5);
        } else if (
            selector == IPActionAddRemoveLiqV3.addLiquiditySingleSy.selector ||
            selector == IPActionSwapPTV3.swapExactSyForPt.selector ||
            selector == IPActionSwapYTV3.swapExactSyForYt.selector
        ) {
            (address v1, address v2, , uint256 v4, ApproxParams memory v5, LimitOrderData memory v6) = abi.decode(
                data,
                (address, address, uint256, uint256, ApproxParams, LimitOrderData)
            );

            newCalldata = abi.encodeWithSelector(selector, v1, v2, _scaleSyInput(v2), v4, v5, v6);
        } else if (selector == IPActionAddRemoveLiqV3.addLiquiditySingleSyKeepYt.selector) {
            (address v1, address v2, , uint256 v4, uint256 v5) = abi.decode(
                data,
                (address, address, uint256, uint256, uint256)
            );

            newCalldata = abi.encodeWithSelector(selector, v1, v2, _scaleSyInput(v2), v4, v5);
        } else {
            revert("UNSUPPORTED_SELECTOR");
        }
    }

    function _scaleTokenInputAndGetValue(TokenInput memory inp) internal returns (uint256 ethValue) {
        if (inp.swapData.swapType != SwapType.NONE && inp.swapData.swapType != SwapType.ETH_WETH) {
            require(inp.swapData.needScale, "SCALE_IS_REQUIRED");
        }

        inp.netTokenIn = _selfBalance(inp.tokenIn);

        if (inp.tokenIn == NATIVE) {
            ethValue = inp.netTokenIn;
        } else if (!approved[inp.tokenIn]) {
            IERC20(inp.tokenIn).forceApprove(ROUTER, type(uint256).max);
            approved[inp.tokenIn] = true;
        }
    }

    function _scaleSyInput(address market) internal returns (uint256 res) {
        _requirePendleMarket(market);
        (IStandardizedYield SY, , ) = IPMarket(market).readTokens();
        res = SY.balanceOf(address(this));

        if (!approved[address(SY)]) {
            IERC20(address(SY)).forceApprove(ROUTER, type(uint256).max);
            approved[address(SY)] = true;
        }
    }

    // Pendle market factories on Arbitrum (pendle-core-v2-public deployments/42161-core.json)
    address internal constant MARKET_FACTORY = 0xf5a7De2D276dbda3EEf1b62A9E718EFf4d29dDC8;
    address internal constant MARKET_FACTORY_V3 = 0x2FCb47B58350cD377f94d3821e7373Df60bD9Ced;
    address internal constant MARKET_FACTORY_V4 = 0xd9f5e9589016da862D2aBcE980A5A5B99A94f3E8;
    address internal constant MARKET_FACTORY_V5 = 0xd29e76c6F15ada0150D10A1D3f45aCCD2098283B;

    /// @dev Only a market created by a Pendle market factory may decide which token Reflector spends.
    function _requirePendleMarket(address market) internal view {
        bool registered = _isMarketOf(MARKET_FACTORY_V5, market) ||
            _isMarketOf(MARKET_FACTORY_V4, market) ||
            _isMarketOf(MARKET_FACTORY_V3, market) ||
            _isMarketOf(MARKET_FACTORY, market);
        require(registered, "INVALID_MARKET");
    }

    function _isMarketOf(address factory, address market) internal view returns (bool) {
        (bool success, bytes memory ret) = factory.staticcall(
            abi.encodeWithSignature("isValidMarket(address)", market)
        );
        return success && ret.length == 32 && abi.decode(ret, (bool));
    }

    /// @dev The token Reflector hands to the Router must be one the market's SY takes directly:
    /// as is (NONE), or as its ETH/WETH counterpart (ETH_WETH). No aggregator route, so no
    /// caller-chosen pendleSwap/extRouter receives Reflector's balance of an arbitrary token.
    function _requireMarketTokenInput(address market, TokenInput memory inp) internal view {
        _requirePendleMarket(market);
        (IStandardizedYield SY, , ) = IPMarket(market).readTokens();
        SwapType swapType = inp.swapData.swapType;
        require(
            (swapType == SwapType.NONE && inp.tokenIn == inp.tokenMintSy) ||
                (swapType == SwapType.ETH_WETH && (inp.tokenIn == NATIVE || inp.tokenMintSy == NATIVE)),
            "INVALID_TOKEN_IN"
        );
        require(SY.isValidTokenIn(inp.tokenMintSy), "INVALID_TOKEN_IN");
    }
}
