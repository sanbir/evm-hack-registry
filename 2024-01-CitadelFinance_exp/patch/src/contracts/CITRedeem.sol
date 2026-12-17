//  _____  _  _              _        _  ______           _                        
// /  __ \(_)| |            | |      | | | ___ \         | |                       
// | /  \/ _ | |_  __ _   __| |  ___ | | | |_/ / ___   __| |  ___   ___  _ __ ___  
// | |    | || __|/ _` | / _` | / _ \| | |    / / _ \ / _` | / _ \ / _ \| '_ ` _ \ 
// | \__/\| || |_| (_| || (_| ||  __/| | | |\ \|  __/| (_| ||  __/|  __/| | | | | |
//  \____/|_| \__|\__,_| \__,_| \___||_| \_| \_|\___| \__,_| \___| \___||_| |_| |_|

// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./interfaces/ICIT.sol";
import "./interfaces/IBCIT.sol";
import "./interfaces/ITreasury.sol";
import "./interfaces/ICITStaking.sol";
import "./interfaces/ICamelotRouter.sol";

contract CitadelRedeem is Ownable, ReentrancyGuard {

    //----------------------VARIABLES----------------------//

    ICIT public CIT;
    IBCIT public bCIT;
    IERC20 public USDC;
    IERC20 public WETH;
    ITreasury public treasury;
    ICITStaking public CITStaking;
    ICamelotRouter public camelotRouter;

    address private CITStakingAddy;

    uint256 public maxRedeemableFixed = 0;
    uint256 public maxRedeemableVariable = 0;

    mapping(address => uint256) private totalbCITRedeemedByUser;

    //----------------------CONSTRUCTOR----------------------//

    constructor(address initialOwner, address _treasury, address _bCIT) Ownable(initialOwner) {
        treasury = ITreasury(_treasury);
        bCIT = IBCIT(_bCIT);
        USDC = IERC20(0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8); // 0xFF970A61A04b1cA14834A43f5dE4533eBDDB5CC8
        WETH = IERC20(0x82aF49447D8a07e3bd95BD0d56f35241523fBab1); // 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1
        camelotRouter = ICamelotRouter(0xc873fEcbd354f5A56E00E710B90EF4201db2448d); // Camelot Arbitrum One 0xc873fEcbd354f5A56E00E710B90EF4201db2448d
    }

    //----------------------SETTERS----------------------//

    function setbCIT(address _bCIT) public onlyOwner {
        bCIT = IBCIT(_bCIT);
    }

    function setCIT(address _CIT) public onlyOwner {
        CIT = ICIT(_CIT);
    }

    function setTreasury(address _treasury) public onlyOwner {
        treasury = ITreasury(_treasury);
    }

    function setCITStaking(address _CITStaking) public onlyOwner {
        CITStaking = ICITStaking(_CITStaking);
        CITStakingAddy = _CITStaking;
    }

    function setMaxRedeemableFixed(uint256 _maxRedeemableFixed) public onlyOwner {
        maxRedeemableFixed += _maxRedeemableFixed;
    }

    function setMaxRedeemableVariable(uint256 _maxRedeemableVariable) public onlyOwner {
        maxRedeemableVariable += _maxRedeemableVariable;
    }

    //----------------------USERS FUNCTIONS----------------------//

    /**
     * 
     * @param underlying the id of the underlying to be distributed - 0 for USDC, 1 for ETH
     * @param token the id of the token to be distributed - 0 for CIT, 1 for bCIT
     * @param amount the amount of CIT to be redeemed
     * @param rate the rate, either fixed or variable - 0 for variable, 1 for fixed
     */
    function redeem(uint256 underlying, uint256 token, uint256 amount, uint8 rate) public nonReentrant {
        require(underlying == 0 || underlying == 1, "Invalid underlying");
        require(token == 0 || token == 1, "Invalid token");
        require(rate == 0 || rate == 1, "Invalid rate");
        require(amount > 0, "Amount must be greater than 0");

        uint256 amountAvailable = CITStaking.redeemCalculator(msg.sender)[token][rate];
        require(amountAvailable > 0, "Nothing to redeem");

        uint256 amountInUnderlying;
        address tokenAddy = underlying == 0 ? address(USDC) : address(WETH);
        // Variable rate
        if (rate == 0) {
            require(amount <= amountAvailable, "Not enough CIT or bCIT to redeem");
            require(amount <= maxRedeemableVariable, "Amount too high");
            maxRedeemableVariable -= amount;
            address[] memory path = new address[](3);

            path[0] = address(CIT); // 1e18
            path[1] = address(WETH);
            path[2] = address(USDC); // 1e6

            uint[] memory a = camelotRouter.getAmountsOut(amount, path);

            if (underlying == 0) {
                amountInUnderlying = a[2]; // result in 6 decimal
            } else {
                amountInUnderlying = a[1]; // result in 18 decimal
            }
        } 
        // Fixed rate
        else {
            uint256 _amount = CITStaking.getCITInUSDAllFixedRates(msg.sender, amount);
            require(amount <= amountAvailable, "Not enough CIT or bCIT to redeem");
            require(amount <= maxRedeemableFixed, "Amount too high");
            maxRedeemableFixed -= amount;
            if (underlying == 1) {
                // FIX: convert the known USD value to WETH at the Uniswap V3 WETH/USDC pool's 30-minute
                // TWAP instead of Camelot's spot reserves, which anyone can move inside the same transaction
                amountInUnderlying = getUSDCInWETHAtTWAP(_amount / 1e12); // result in 18 decimal
            } else {
                amountInUnderlying = _amount / 1e12; // 1e6 is the decimals of USDC, so 18 - 12 = 6
            }
        }

        if (token == 0) {
            CIT.burn(CITStakingAddy, amount);
            CITStaking.removeStaking(msg.sender, address(CIT), rate, amount);
        } else if (token == 1) {
            totalbCITRedeemedByUser[msg.sender] += amount;
            bCIT.burn(CITStakingAddy, amount);
            CITStaking.removeStaking(msg.sender, address(bCIT), rate, amount);
        }

        treasury.distributeRedeem(tokenAddy, amountInUnderlying, msg.sender);
    }

    //----------------------CALCULATORS----------------------//

    function getTreasuryBalanceETHinUSDC() private view returns (uint256) {
        uint256 amount = address(treasury).balance + WETH.balanceOf(address(treasury));
        address[] memory path = new address[](2);

        path[0] = address(WETH);
        path[1] = address(USDC);

        uint[] memory a = camelotRouter.getAmountsOut(amount, path); // result in 6 decimal

        return a[1];
    }

    function getTotalTreasuryBalance() public view returns (uint256) {
        return USDC.balanceOf(address(treasury)) + getTreasuryBalanceETHinUSDC();
    }

    // FIX: the WETH/USDC Uniswap V3 pool and the window of its built-in price oracle
    IUniswapV3PoolOracle private constant WETH_USDC_V3 = IUniswapV3PoolOracle(0xC31E54c7a869B9FcBEcc14363CF510d1c41fa443);
    uint32 private constant TWAP_PERIOD = 1800; // 30 minutes

    // FIX: WETH worth `usdcAmount` USDC at the pool's time-weighted average price (Uniswap OracleLibrary
    // consult + getQuoteAtTick). A price pushed inside the current block barely moves a 30-minute average.
    function getUSDCInWETHAtTWAP(uint256 usdcAmount) private view returns (uint256) {
        uint32[] memory secondsAgos = new uint32[](2);
        secondsAgos[0] = TWAP_PERIOD;
        (int56[] memory tickCumulatives, ) = WETH_USDC_V3.observe(secondsAgos);
        int56 delta = tickCumulatives[1] - tickCumulatives[0];
        int24 tick = int24(delta / int56(uint56(TWAP_PERIOD)));
        if (delta < 0 && (delta % int56(uint56(TWAP_PERIOD)) != 0)) tick--; // round towards negative infinity

        // token0 = WETH, token1 = USDC: the ratio is USDC (1e6) per WETH (1e18)
        uint256 sqrtRatioX96 = getSqrtRatioAtTick(tick);
        uint256 ratioX128 = (sqrtRatioX96 * sqrtRatioX96) >> 64;
        return (usdcAmount << 128) / ratioX128;
    }

    // FIX: Uniswap V3 TickMath.getSqrtRatioAtTick (sqrt(1.0001^tick) as a Q64.96 number)
    function getSqrtRatioAtTick(int24 tick) private pure returns (uint256) {
        uint256 absTick = tick < 0 ? uint256(-int256(tick)) : uint256(int256(tick));
        require(absTick <= 887272, 'T');

        uint256 ratio = absTick & 0x1 != 0 ? 0xfffcb933bd6fad37aa2d162d1a594001 : 0x100000000000000000000000000000000;
        if (absTick & 0x2 != 0) ratio = (ratio * 0xfff97272373d413259a46990580e213a) >> 128;
        if (absTick & 0x4 != 0) ratio = (ratio * 0xfff2e50f5f656932ef12357cf3c7fdcc) >> 128;
        if (absTick & 0x8 != 0) ratio = (ratio * 0xffe5caca7e10e4e61c3624eaa0941cd0) >> 128;
        if (absTick & 0x10 != 0) ratio = (ratio * 0xffcb9843d60f6159c9db58835c926644) >> 128;
        if (absTick & 0x20 != 0) ratio = (ratio * 0xff973b41fa98c081472e6896dfb254c0) >> 128;
        if (absTick & 0x40 != 0) ratio = (ratio * 0xff2ea16466c96a3843ec78b326b52861) >> 128;
        if (absTick & 0x80 != 0) ratio = (ratio * 0xfe5dee046a99a2a811c461f1969c3053) >> 128;
        if (absTick & 0x100 != 0) ratio = (ratio * 0xfcbe86c7900a88aedcffc83b479aa3a4) >> 128;
        if (absTick & 0x200 != 0) ratio = (ratio * 0xf987a7253ac413176f2b074cf7815e54) >> 128;
        if (absTick & 0x400 != 0) ratio = (ratio * 0xf3392b0822b70005940c7a398e4b70f3) >> 128;
        if (absTick & 0x800 != 0) ratio = (ratio * 0xe7159475a2c29b7443b29c7fa6e889d9) >> 128;
        if (absTick & 0x1000 != 0) ratio = (ratio * 0xd097f3bdfd2022b8845ad8f792aa5825) >> 128;
        if (absTick & 0x2000 != 0) ratio = (ratio * 0xa9f746462d870fdf8a65dc1f90e061e5) >> 128;
        if (absTick & 0x4000 != 0) ratio = (ratio * 0x70d869a156d2a1b890bb3df62baf32f7) >> 128;
        if (absTick & 0x8000 != 0) ratio = (ratio * 0x31be135f97d08fd981231505542fcfa6) >> 128;
        if (absTick & 0x10000 != 0) ratio = (ratio * 0x9aa508b5b7a84e1c677de54f3e99bc9) >> 128;
        if (absTick & 0x20000 != 0) ratio = (ratio * 0x5d6af8dedb81196699c329225ee604) >> 128;
        if (absTick & 0x40000 != 0) ratio = (ratio * 0x2216e584f5fa1ea926041bedfe98) >> 128;
        if (absTick & 0x80000 != 0) ratio = (ratio * 0x48a170391f7dc42444e8fa2) >> 128;

        if (tick > 0) ratio = type(uint256).max / ratio;
        return (ratio >> 32) + (ratio % (1 << 32) == 0 ? 0 : 1);
    }

    //---------------------- GETTERS ----------------------//

    function getTotalbCITRedeemedByUser(address user) public view returns (uint256) {
        return totalbCITRedeemedByUser[user];
    }
}

// FIX: the Uniswap V3 pool's price oracle
interface IUniswapV3PoolOracle {
    function observe(uint32[] calldata secondsAgos) external view returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
}
