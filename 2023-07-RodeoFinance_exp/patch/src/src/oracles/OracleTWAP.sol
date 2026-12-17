// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import {IERC20} from "../interfaces/IERC20.sol";
import {IOracle} from "../interfaces/IOracle.sol";

contract OracleTWAP {
    error Unauthorized();

    IOracle public oracle;
    int256[4] public prices;
    uint256 public lastIndex;
    uint256 public lastTimestamp;
    uint256 public constant updateInterval = 30 minutes;
    int256 internal constant MAX_DEVIATION_PCT = 10; // max % any sample may differ from the average
    int256 internal constant MAX_STEP_PCT = 5; // max % a new sample may move from the previous one
    mapping(address => bool) public exec;

    event Updated(int256 price);
    event FileAddress(bytes32 indexed what, address data);

    constructor(address _oracle) {
        oracle = IOracle(_oracle);
        int256 price = currentPrice();
        prices = [price, price, price, price];
        lastTimestamp = block.timestamp;
        exec[msg.sender] = true;
    }

    modifier auth() {
        if (!exec[msg.sender]) revert Unauthorized();
        _;
    }

    function file(bytes32 what, address data) external auth {
        if (what == "exec") exec[data] = !exec[data];
        emit FileAddress(what, data);
    }

    function decimals() external pure returns (uint8) {
        return 18;
    }

    function latestAnswer() external view returns (int256) {
        require(block.timestamp < lastTimestamp + (updateInterval * 2), "stale price");
        int256 price = (prices[0] + prices[1] + prices[2] + prices[3]) / 4;
        for (uint256 i = 0; i < 4; i++) {
            int256 diff = prices[i] > price ? prices[i] - price : price - prices[i];
            require(diff * 100 <= price * MAX_DEVIATION_PCT, "price deviation");
        }
        return price;
    }

    function update() external auth {
        require(block.timestamp > lastTimestamp + updateInterval, "before next update");
        int256 last = prices[lastIndex];
        int256 price = currentPrice();
        int256 maxStep = last * MAX_STEP_PCT / 100;
        if (price > last + maxStep) price = last + maxStep;
        if (price < last - maxStep) price = last - maxStep;
        lastIndex = (lastIndex + 1) % 4;
        prices[lastIndex] = price;
        lastTimestamp = block.timestamp;
        emit Updated(prices[lastIndex]);
    }

    function currentPrice() public view returns (int256) {
        return oracle.latestAnswer() * 1e18 / int256(10 ** oracle.decimals());
    }
}
