// SPDX-License-Identifier: MIT
// Compatible with OpenZeppelin Contracts ^5.0.0
pragma solidity ^0.8.22;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

// v0.8.26

interface IQuoterV2 {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    function quoteExactInputSingle(QuoteExactInputSingleParams memory params)
        external
        returns (
            uint256 amountOut,
            uint160 sqrtPriceX96After,
            uint32 initializedTicksCrossed,
            uint256 gasEstimate
        );
}

contract YULIAISWAPV2 is Pausable, Ownable {
    /* ========== STRUCTS ========== */

    /* ========== LIBs ========== */
    using SafeERC20 for IERC20;

    /* ========== STATE VARIABLES ========== */
    address public USDTAddress;
    address public receiver;

    address public quoterV2Address = 0xB048Bbc1Ee6b733FFfCFb9e9CeF7375518e25997;

    address public ERC20Token;
    address public receiverFee; // 官方接收手续费的地址

    // swap
    uint256 public sellFee = 5; // 5%
    uint256 public depositMinimum; // 最小充值代币
    bool public isLimitInteger; // 充值金额是否限制整数倍

    uint256 public ticketExchangeNFTPrice = 0.00025 ether; // 价值1u的主币手续费

    uint24 public feeRate = 500;

    uint256[] public blockNumbers;

    /* ========== EVENTS ========== */

    event withdrawEvent(uint256 indexed createdAt);

    event SellTokenEvent(
        uint256 indexed createdAt,
        address indexed caller,
        uint256 indexed amount,
        uint256 fee,
        uint256 outAmount
    );

    event BuyTokenEvent(
        uint256 indexed createdAt,
        address indexed caller,
        uint256 indexed amount,
        uint256 fee,
        uint256 outAmount
    );

    constructor(address initialOwner) Ownable(initialOwner) {
        receiver = address(this);

        USDTAddress = 0x55d398326f99059fF775485246999027B3197955;

        depositMinimum = 10 ether;
        isLimitInteger = true;
    }

    receive() external payable {}

    /* ========== MODIFIER FUNCTIONS ========== */
    modifier updateBlockNumber() {
        _;
        blockNumbers.push(block.number);
    }

    /* ========== UTILS FUNCTIONS ========== */

    function blockCount() public view returns (uint256) {
        return blockNumbers.length;
    }

    function calMod(uint256 x, uint256 y) public pure returns (uint256) {
        return x % y;
    }

    /* ========== READ FUNCTIONS ========== */

    function getFullQuote(IQuoterV2.QuoteExactInputSingleParams memory params)
        public
        returns (
            uint256 amountOut,
            uint160 sqrtPriceX96After,
            uint32 initializedTicksCrossed,
            uint256 gasEstimate
        )
    {
        return IQuoterV2(quoterV2Address).quoteExactInputSingle(params);
    }

    function getPairPrice(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint24 fee
    ) public returns (uint256 amountOut) {
        IQuoterV2.QuoteExactInputSingleParams memory params = IQuoterV2
            .QuoteExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                amountIn: amountIn,
                fee: fee,
                sqrtPriceLimitX96: 0
            });
        (amountOut, , , ) = IQuoterV2(quoterV2Address).quoteExactInputSingle(
            params
        );
    }

    function getPrice(
        address tokenIn,
        address tokenOut,
        uint24 fee
    ) public returns (uint256) {
        return this.getPairPrice(tokenIn, tokenOut, 10**18, fee);
    }

    /* ========== WRITE FUNCTIONS ========== */

    function sellToken(uint256 amount)
        external
        payable
        whenNotPaused
        updateBlockNumber
    {
        require(
            msg.value == ticketExchangeNFTPrice,
            "Incorrect payment amount"
        );

        require(amount > 0, "Invalid amount");

        if (isLimitInteger) {
            require(
                calMod(amount, depositMinimum) == 0,
                "Amount not multiple of depositMinimum"
            );
        }

        _requireSpotNearTwap(); // token -> u, only at a price close to the pool's TWAP
        uint256 tokenUSDTAmount = getPairPrice(
            ERC20Token,
            USDTAddress,
            amount,
            feeRate
        );

        // calculate swap fee
        uint256 fee = (tokenUSDTAmount * sellFee) / 100;
        uint256 actualAmount = tokenUSDTAmount - fee;

        // transfer token from user to contract
        IERC20(ERC20Token).safeTransferFrom(msg.sender, receiver, amount);

        // transfer fee USDT from user to contract
        IERC20(USDTAddress).safeTransfer(receiverFee, fee);

        // transfer USDT from contract to user
        IERC20(USDTAddress).safeTransfer(msg.sender, actualAmount);

        emit SellTokenEvent(
            block.timestamp,
            msg.sender,
            amount,
            fee,
            actualAmount
        );
    }

    function buyToken(uint256 amount)
        external
        payable
        whenNotPaused
        updateBlockNumber
    {
        require(
            msg.value == ticketExchangeNFTPrice,
            "Incorrect payment amount"
        );

        require(amount > 0, "Invalid amount");

        if (isLimitInteger) {
            require(
                calMod(amount, depositMinimum) == 0,
                "Amount not multiple of depositMinimum"
            );
        }

        _requireSpotNearTwap(); // u -> token, only at a price close to the pool's TWAP
        uint256 tokenAmount = getPairPrice(
            USDTAddress,
            ERC20Token,
            amount,
            feeRate
        );

        // transfer USDT token from user to contract
        IERC20(USDTAddress).safeTransferFrom(msg.sender, receiver, amount);

        // transfer Token from contract to user
        IERC20(ERC20Token).safeTransfer(msg.sender, tokenAmount);

        emit BuyTokenEvent(block.timestamp, msg.sender, amount, 0, tokenAmount);
    }

    /* ========== ADMIN FUNCTIONS ========== */

    function withdrawX(address _receiver) public onlyOwner {
        (bool success, ) = payable(_receiver).call{
            value: address(this).balance
        }("");
        require(success, "withdraw failed");

        emit withdrawEvent(block.timestamp);
    }

    function withdrawTokenX(
        address _receiver,
        address _token,
        uint256 amount
    ) external onlyOwner {
        require(amount > 0, "invalid amount");
        require(_receiver != address(0), "zero address");

        uint256 balance = IERC20(_token).balanceOf(address(this));
        require(balance >= amount, "insufficient balance");

        // transfer token from contract to receiver
        IERC20(_token).safeTransfer(_receiver, amount);

        emit withdrawEvent(block.timestamp);
    }

    function pause() public onlyOwner {
        _pause();
    }

    function unpause() public onlyOwner {
        _unpause();
    }

    function setUSDTAddress(address _new) external onlyOwner {
        require(_new != address(0), "zero address");
        USDTAddress = _new;
    }

    function setReceiver(address _new) public onlyOwner {
        receiver = _new;
    }

    function setToken(address _token) public onlyOwner {
        ERC20Token = _token;
    }

    function setReceiverFee(address _token) public onlyOwner {
        receiverFee = _token;
    }

    function setTicketExchangeNFTPrice(uint256 _new) public onlyOwner {
        ticketExchangeNFTPrice = _new;
    }

    function setSellFee(uint256 _new) public onlyOwner {
        sellFee = _new;
    }

    function setDepositMinimum(uint256 _value) public onlyOwner {
        depositMinimum = _value;
    }

    function setDepositIsLimitInteger(bool _value) public onlyOwner {
        isLimitInteger = _value;
    }

    function setFee(uint24 _new) public onlyOwner {
        feeRate = _new;
    }

    function setQuoterV2Address(address _new) external onlyOwner {
        require(_new != address(0), "zero address");
        quoterV2Address = _new;
    }

    /* ========== PRICE GUARD ========== */
    // The quoter prices at the pool's spot price, which one large swap moves within the
    // same transaction. Settle only when the spot tick is within MAX_TICK_DEVIATION
    // (~2%) of the pool's TWAP_WINDOW time-weighted average tick.
    uint32 internal constant TWAP_WINDOW = 30 minutes;
    int56 internal constant MAX_TICK_DEVIATION = 200; // 1.0001^200 = ~2.02%
    bytes32 internal constant POOL_INIT_CODE_HASH = 0x6ce8eb472fa82df5469c6ab6d485f17c3ad13c8cd7af59b3d4a8026c5ce0f7e2;

    function _requireSpotNearTwap() internal view {
        (address token0, address token1) = ERC20Token < USDTAddress ? (ERC20Token, USDTAddress) : (USDTAddress, ERC20Token);
        IPancakeV3PoolOracle pool = IPancakeV3PoolOracle(address(uint160(uint256(keccak256(abi.encodePacked(
            hex"ff", IQuoterV2Deployer(quoterV2Address).deployer(), keccak256(abi.encode(token0, token1, feeRate)), POOL_INIT_CODE_HASH
        ))))));
        (, int24 spotTick, , , , , ) = pool.slot0();
        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = TWAP_WINDOW;
        (int56[] memory tickCumulatives, ) = pool.observe(secondsAgos); // reverts "OLD" without TWAP_WINDOW of history
        int56 deviation = int56(spotTick) - (tickCumulatives[1] - tickCumulatives[0]) / int56(uint56(TWAP_WINDOW));
        require(deviation <= MAX_TICK_DEVIATION && deviation >= -MAX_TICK_DEVIATION, "Spot price deviates from TWAP");
    }
}

interface IQuoterV2Deployer {
    function deployer() external view returns (address);
}

interface IPancakeV3PoolOracle {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint32, bool);
    function observe(uint32[] calldata secondsAgos) external view returns (int56[] memory, uint160[] memory);
}
