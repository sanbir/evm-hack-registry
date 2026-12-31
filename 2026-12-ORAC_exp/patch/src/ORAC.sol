// SPDX-License-Identifier: MIT
pragma solidity 0.8.17;

import "./ERC20StandardToken.sol";
import "./Ownable.sol";
import "./IPancake.sol";

contract ORAC is ERC20StandardToken, Ownable {

    mapping (address => bool) public isExcludedFromFees;
    address private constant projectAddress = 0xa8dd721be2aD2731cC30D479780115eC99c1982b;
    address private constant deadAddress = 0x000000000000000000000000000000000000dEaD;
    address public stakeContract;
    address public immutable usdtPair;
    uint256 public lastTime = 1767024000;

    constructor(string memory symbol_, string memory name_, uint8 decimals_, uint256 totalSupply_) ERC20StandardToken(symbol_, name_, decimals_, totalSupply_) {
        address factory = 0xcA143Ce32Fe78f1f7019d7d551a6402fC5350c73;
        address usdt = 0x55d398326f99059fF775485246999027B3197955;
        usdtPair = pairFor(factory, usdt, address(this));
        isExcludedFromFees[0x37725E7e175438113C59E95a49E7ca19401Bd4B2] = true;
    }

    function pairFor(address factory, address tokenA, address tokenB) internal pure returns (address pair_) {
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        pair_ = address(uint160(uint(keccak256(abi.encodePacked(
                hex'ff',
                factory,
                keccak256(abi.encodePacked(token0, token1)),
                hex'00fb7f630766e6a796048ea87d01acd3068e8ff67d078148a3fa3f4a84f69bd5'
        )))));
    }

    function setContract(address s) external onlyOwner {
        stakeContract = s;
    }

    function setExcludeFee(address a, bool b) external onlyOwner {
        isExcludedFromFees[a] = b;
    }

    function setTime(uint256 t) external onlyOwner {
        lastTime = t;
    }

    function _transfer(address from, address to, uint256 amount) internal override {
        address pair = usdtPair;
        if(from != pair && to != pair) {
            super._transfer(from, to, amount);
            return;
        }
        if(isExcludedFromFees[from] || isExcludedFromFees[to] || to == stakeContract) {
            super._transfer(from, to, amount);
            return;
        }

        require(from != pair, 'can not buy');
        _subSenderBalance(from, amount);
        uint256 feeAmount = amount/20;
        _addReceiverBalance(from, projectAddress, feeAmount);
        _addReceiverBalance(from, to, amount - feeAmount);
    }

    function recyclePair() external {
        if(block.timestamp >= lastTime + 86400) {
            lastTime = block.timestamp;
            address pair = usdtPair;
            super._transfer(pair, deadAddress, balanceOf(pair)/400);
            IPancakePair(pair).sync();
        }
    }
}