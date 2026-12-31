// SPDX-License-Identifier: MIT
/*
                 .-'''''''-.
             _.-'  /\   /\  '-._
           .'   __/  '-'  \__   '.
          /   .' (_)     (_) '.   \
         / /\/   _\       /_   \/\ \
        / /  |  ( o\     /o )  |  \ \
        \ \  |   '-'  ^  '-'   |  / /
         \/\  \    .-===-.    /  /\/
         / /   |  /  \_/  \  |   \ \
         \ \    \ \___|___/ /    / /
          \/\    '.  \_/  .'    /\/
             \ /\  '.___.'  /\ /
              V  \ /\   /\ /  V
                  V  \_/  V
*/
pragma solidity 0.8.24;

import {FixedSupplyERC20} from "./FixedSupplyERC20.sol";
import {TaxRules} from "./libraries/TaxRules.sol";
import {TaxCalculator} from "./TaxCalculator.sol";
import {ReferralRules} from "./libraries/ReferralRules.sol";
import {SafeMath} from "./libraries/SafeMath.sol";
import {IERC20Minimal} from "./interfaces/IERC20Minimal.sol";
import {IV2Pair} from "./interfaces/IV2Pair.sol";
import {IPancakeRouterV2} from "./interfaces/IPancakeRouterV2.sol";
import {IPancakeFactoryV2} from "./interfaces/IPancakeFactoryV2.sol";
import {OpeningPair} from "./libraries/OpeningPair.sol";
import {IIncentivePool} from "./interfaces/IIncentivePool.sol";
import {ReferralRegistry} from "./ReferralRegistry.sol";
import {DividendPool} from "./DividendPool.sol";
import {IDividendPoolFactory} from "./interfaces/IDividendPoolFactory.sol";
import {TaxSettlement, SettlementReceiver, ISettlementPair} from "./TaxSettlement.sol";
import {RecoveryAccess} from "./RecoveryAccess.sol";
import {SkcSellRouter} from "./SkcSellRouter.sol";
import {SkcBuyRouter} from "./SkcBuyRouter.sol";
import {IAggregatorV3} from "./interfaces/IAggregatorV3.sol";

contract SKCToken is FixedSupplyERC20, RecoveryAccess {
    using SafeMath for uint256;

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address public constant BSC_SMART_ROUTER = 0x13f4EA83D0bd40E75C8222255bc855a974568Dd4;
    uint256 public constant CIRCULATING_FLOOR = TaxRules.BURN_FLOOR;

    uint256 private constant MIN_DIVIDEND_HOLDING = 2_000_000 ether;
    DividendPool public immutable dividendPool;
    address public immutable pauseWallet;
    address public immutable pair;
    address public immutable router;
    SkcSellRouter public immutable sellRouter;
    SkcBuyRouter public immutable buyRouter;
    address public constant wbnb = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;

    address public immutable technologyWalletA;
    address public immutable technologyWalletB;
    address public immutable technologyWalletC;
    address public immutable daoWallet;
    address public immutable bootstrapHolder;
    address public airdropWallet;
    address public bootstrapAdmin;
    address public incentivePool;
    ReferralRegistry public referralRegistry;
    bool public immutable tokenIs0;
    uint256 public openingPriceX18;
    uint256 public openingSkcReserve;
    uint256 public dailyHighX18;
    uint256 public priceDay;
    uint256 public maxRemovalBps;
    uint256 public pendingRemovalGross;
    uint256 public tierOnePressureTaxCapBps;
    bool public modulesConfigured;
    bool public tradingOpen;

    address public openingLiquidity;

    uint256 public pendingHolderSkc;
    uint256 public pendingShareholderSkc;
    uint256 public pendingTechnologySkc;
    uint256 public pendingDaoSkc;
    uint256 public pendingLiquidityReturnSkc;
    SettlementReceiver public immutable settlementReceiver;
    uint256 public maxSettlementSkc;
    uint256 public settlementSlippageBps;
    uint256 public liquidityCarrySkc;
    uint256 public liquidityCarryWbnb;
    uint256 public airdropCounter;
    mapping(address wallet => bool) public isAirdropAddress;

    uint256 public cachedPriceBlock;
    uint256 public cachedPriceX18;
    uint256 public cachedDrawdownBps;
    bool public cachedPriceHealthy;
    bool public burnPermanentlyStopped;

    bool public securityPaused;
    uint8 public pauseReason;
    uint8 public constant PAUSE_SUPPLY = 1;
    uint8 public constant PAUSE_INCENTIVE_OUTFLOW = 2;
    uint8 public constant PAUSE_DIVIDEND_OUTFLOW = 3;
    bool private _rewardInFlight;
    address private _expectedRewardRecipient;
    uint256 private _expectedPoolReward;

    uint256 public constant LP_MARKER = 1;
    uint256 public constant MIN_LP_STASH = 1e12;

    bytes32 private constant DIVIDEND_POOL_FACTORY_CODEHASH =
        0x507508697bf2a68a261ce3193a02b8ad0913a60244509badeff37cfd32475da4;

    mapping(address account => uint256 blockNumber) public lastReceivedBlock;
    mapping(address account => uint256 blockNumber) public lastSoldBlock;

    IAggregatorV3 public constant bnbUsdFeed =
        IAggregatorV3(0x0567F2323251f0Aab15c8dFb1967E4e8A7D42aeE);

    enum TransferKind {
        Transfer,
        Buy,
        Sell
    }

    event ModulesConfigured(address indexed incentivePool, uint256 maxRemovalBps);
    event PoolRemoval(uint256 grossProcessed, uint256 burned, uint256 toIncentive);
    event TradingOpened(uint256 openingPriceX18);
    event TransactionContext(
        address indexed from, address indexed to, TransferKind kind, uint256 blockNumber
    );
    event TaxCollected(
        address indexed account,
        bool indexed isSell,
        uint256 holder,
        uint256 shareholder,
        uint256 technology,
        uint256 dao,
        uint256 burned,
        uint256 liquidityReturn
    );
    event TaxSettled(
        uint256 batchSkc, uint256 swappedSkc, uint256 receivedWbnb, uint256[5] wbnbByRole
    );
    event LiquidityReturned(uint256 skc, uint256 wbnbAmount, uint256 burnedLp);
    event SettlementLimits(uint256 maxSkc, uint256 slippageBps);
    event BurnStoppedPermanently(uint256 circulatingSupply);
    event SecurityPaused(uint8 indexed reason, address indexed from, address indexed to);
    event AirdropCreated(address indexed recipient, uint256 amount, uint256 nonce);
    event ForeignTokenRecovered(address indexed token, address indexed recipient, uint256 amount);
    event NativeAssetRecovered(address indexed recipient, uint256 amount);

    modifier onlyBootstrapAdmin() {
        require(msg.sender == bootstrapAdmin && !tradingOpen, "SKC: bootstrap closed");
        _;
    }

    constructor(
        string memory name_,
        string memory symbol_,
        address initialHolder_,
        address router_,
        address technologyWalletA_,
        address technologyWalletB_,
        address technologyWalletC_,
        address daoWallet_,
        address pauseWallet_,
        address shareholderNft_,
        address dividendPoolFactory_,
        uint256 firstNftId_
    )
        FixedSupplyERC20(name_, symbol_, initialHolder_)
    {
        require(pauseWallet_ != address(0), "SKC: zero pause wallet");
        require(router_ != address(0), "SKC: zero router");
        require(
            technologyWalletA_ != address(0) && technologyWalletB_ != address(0)
                && technologyWalletC_ != address(0),
            "SKC: zero technology wallet"
        );
        require(daoWallet_ != address(0), "SKC: zero DAO wallet");

        IPancakeRouterV2 routerContract = IPancakeRouterV2(router_);
        require(wbnb.code.length != 0, "SKC: missing BSC WBNB");
        (address pairAddress, bool skcFirst) =
            OpeningPair.resolve(IPancakeFactoryV2(routerContract.factory()), address(this), wbnb);

        router = router_;
        pair = pairAddress;
        tokenIs0 = skcFirst;
        sellRouter = new SkcSellRouter(address(this), wbnb, pairAddress, tokenIs0);
        buyRouter = new SkcBuyRouter(address(this), wbnb, pairAddress, tokenIs0);
        technologyWalletA = technologyWalletA_;
        technologyWalletB = technologyWalletB_;
        technologyWalletC = technologyWalletC_;
        daoWallet = daoWallet_;
        bootstrapHolder = initialHolder_;
        bootstrapAdmin = msg.sender;
        pauseWallet = pauseWallet_;
        settlementReceiver = new SettlementReceiver(IERC20Minimal(wbnb), bnbUsdFeed);

        require(
            dividendPoolFactory_.codehash == DIVIDEND_POOL_FACTORY_CODEHASH,
            "SKC: invalid dividend factory"
        );
        address poolAddress = IDividendPoolFactory(dividendPoolFactory_).deployDividendPool(
            address(this), wbnb, shareholderNft_, firstNftId_, address(settlementReceiver),
            address(TaxCalculator)
        );
        require(poolAddress.code.length != 0, "SKC: missing dividend pool");
        DividendPool pool = DividendPool(payable(poolAddress));
        require(
            pool.token() == address(this) && address(pool.wbnb()) == wbnb
                && address(pool.nft()) == shareholderNft_ && pool.firstId() == firstNftId_
                && pool.settlementReceiver() == address(settlementReceiver)
                && pool.taxCalculator() == address(TaxCalculator)
                && pool.dividendPoolFactory() == dividendPoolFactory_
                && pool.recoveryAdmin() == recoveryAdmin
                && pool.operationsAddress() == operationsAddress,
            "SKC: invalid dividend pool"
        );
        dividendPool = pool;
        _syncDividendHolder(initialHolder_);
    }

    receive() external payable {}

    function recoverForeignToken(address foreignToken)
        external
        onlyRecoveryCaller
        nonReentrant
    {
        require(foreignToken != address(this), "SKC: cannot recover SKC");
        require(foreignToken != pair, "SKC: cannot recover LP stash");
        require(foreignToken.code.length != 0, "SKC: invalid asset");
        uint256 balance = IERC20Minimal(foreignToken).balanceOf(address(this));

        uint256 reserved = foreignToken == wbnb ? liquidityCarryWbnb : 0;
        require(balance > reserved, "SKC: no recoverable balance");
        uint256 amount = balance.sub(reserved);
        (bool ok, bytes memory result) =
            foreignToken.call(abi.encodeCall(IERC20Minimal.transfer, (operationsAddress, amount)));
        require(ok && (result.length == 0 || abi.decode(result, (bool))), "SKC: recovery failed");
        emit ForeignTokenRecovered(foreignToken, operationsAddress, amount);
    }

    function recoverNativeAsset()
        external
        onlyRecoveryCaller
        nonReentrant
    {

        uint256 amount = address(this).balance;
        require(amount != 0, "SKC: no native balance");
        (bool ok,) = payable(operationsAddress).call{value: amount}("");
        require(ok, "SKC: native recovery failed");
        emit NativeAssetRecovered(operationsAddress, amount);
    }

    function configureModules(
        address incentivePool_,
        address airdropWallet_,
        address referralRegistry_,
        uint256 tierOneCapBps_,
        uint256 maxSettlementSkc_,
        uint256 settlementSlippageBps_,
        uint256 maxRemovalBps_
    ) external onlyBootstrapAdmin nonReentrant {
        require(!modulesConfigured, "SKC: modules already configured");
        require(
            incentivePool_ != address(0) && airdropWallet_ != address(0)
                && referralRegistry_ != address(0),
            "SKC: zero module"
        );
        require(tierOneCapBps_ == 1_500 || tierOneCapBps_ == 1_900, "SKC: invalid pressure cap");

        require(maxSettlementSkc_ <= totalSupply, "SKC: settlement cap");
        require(
            settlementSlippageBps_ >= 26 && settlementSlippageBps_ <= 1_000,
            "SKC: settlement slippage"
        );
        maxSettlementSkc = maxSettlementSkc_;
        settlementSlippageBps = settlementSlippageBps_;

        require(maxRemovalBps_ != 0 && maxRemovalBps_ <= 10_000, "SKC: removal cap");
        maxRemovalBps = maxRemovalBps_;
        require(
            IIncentivePool(incentivePool_).token() == address(this),
            "SKC: wrong incentive pool token"
        );
        require(
            IIncentivePool(incentivePool_).operationsAddress() == operationsAddress,
            "SKC: wrong pool operations address"
        );
        require(
            IIncentivePool(incentivePool_).recoveryAdmin() == recoveryAdmin,
            "SKC: wrong pool recovery admin"
        );

        require(
            ReferralRegistry(referralRegistry_).token() == address(this) && balanceOf[referralRegistry_] == 0,
            "SKC: wrong referral token"
        );
        incentivePool = incentivePool_;
        airdropWallet = airdropWallet_;

        dividendPool.syncHolder(incentivePool_, 0);
        dividendPool.syncHolder(airdropWallet_, 0);
        referralRegistry = ReferralRegistry(referralRegistry_);
        tierOnePressureTaxCapBps = tierOneCapBps_;
        modulesConfigured = true;
        emit SettlementLimits(maxSettlementSkc_, settlementSlippageBps_);
        emit ModulesConfigured(incentivePool_, maxRemovalBps_);
    }

    function recordOpening() external nonReentrant {
        require(
            modulesConfigured && ISettlementPair(pair).totalSupply() != 0 && openingPriceX18 == 0,
            "SKC: opening record"
        );

        if (msg.sender != bootstrapHolder && msg.sender.code.length != 0) {
            require(balanceOf[msg.sender] == 0, "SKC: opening record");
            openingLiquidity = msg.sender;
        }
        (uint256 base, uint256 quote) = _settlementReserves();
        openingSkcReserve = base;
        openingPriceX18 = quote.mul(1 ether).div(base);

        if (maxSettlementSkc == 0) maxSettlementSkc = totalSupply;
        require(openingPriceX18 != 0, "SKC: opening pool too small");
    }

    function openTrading() external onlyBootstrapAdmin nonReentrant {
        require(openingPriceX18 != 0, "SKC: opening not recorded");
        dailyHighX18 = openingPriceX18;
        priceDay = block.timestamp.div(1 days);
        ISettlementPair lp = ISettlementPair(pair);
        require(lp.balanceOf(address(this)) >= MIN_LP_STASH, "SKC: LP stash missing");
        if (lp.balanceOf(pair) == 0) _parkLpMarker();
        cachedPriceBlock = block.number;
        cachedPriceX18 = openingPriceX18;
        cachedPriceHealthy = true;
        settlementReceiver.seedOpeningQuote();
        tradingOpen = true;
        bootstrapAdmin = address(0);
        referralRegistry.closeImports();
        emit TradingOpened(openingPriceX18);
    }

    function poolRewardTransfer(address recipient, uint256 amount) external returns (bool) {
        require(msg.sender == incentivePool, "SKC: incentive pool only");
        require(
            amount != 0 && recipient == _expectedRewardRecipient && amount == _expectedPoolReward,
            "SKC: reward context missing"
        );
        require(recipient != address(0) && amount > 0, "SKC: invalid reward");
        _expectedPoolReward = 0;
        _expectedRewardRecipient = address(0);
        lastReceivedBlock[recipient] = block.number;
        _rewardInFlight = true;
        _move(incentivePool, recipient, amount);
        _rewardInFlight = false;
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal override {
        require(from != address(0), "ERC20: transfer from zero address");
        require(to != address(0), "ERC20: transfer to zero address");

        if (amount != 0) {
            require(!_isOtherPool(from) && !_isOtherPool(to), "SKC: unsupported pool");
        }
        if (!tradingOpen) {
            require(
                msg.sender == bootstrapAdmin || from == bootstrapHolder, "SKC: trading not open"
            );
            _move(from, to, amount);
            return;
        }

        _sampleBlockPrice();
        if (amount == 0 && (from == pair || to == pair)) {
            _move(from, to, 0);
            return;
        }
        if (!securityPaused && !dividendPool.auditFunds()) {
            _securityPause(PAUSE_DIVIDEND_OUTFLOW, from, to);
        }
        bool paused = securityPaused;

        TaxRules.Tier tier = TaxRules.tierForPrice(cachedPriceX18, openingPriceX18);
        TransferKind kind = to == pair
            ? TransferKind.Sell
            : from == pair ? TransferKind.Buy : TransferKind.Transfer;

        if (paused && kind != TransferKind.Transfer) {
            require(kind == TransferKind.Sell && from == pauseWallet, "SKC: security paused");
        }

        if (kind == TransferKind.Sell) {
            require(lastReceivedBlock[from] != block.number, "SKC: received this block");
            lastSoldBlock[from] = block.number;

            if (!paused && from != address(this) && from != pair) {
                settlementReceiver.checkSellLimit(from, amount, cachedPriceX18);
            }
        } else if (kind == TransferKind.Buy) {
            require(lastSoldBlock[to] != block.number, "SKC: sold this block");
            lastReceivedBlock[to] = block.number;
        } else if (amount != 0 && (paused || lastReceivedBlock[from] == block.number)) {

            lastReceivedBlock[to] = block.number;
        }

        if (kind != TransferKind.Buy && !paused) _settlePendingTaxes();
        if (kind == TransferKind.Transfer) {
            _move(from, to, amount);
            referralRegistry.onTransfer(from, to, amount, msg.sender == from);
        } else if (paused) {

            _move(from, to, amount);
        } else {

            if (kind == TransferKind.Sell && from != pair) {
                _processPreviousRemoval(tier);
                pendingRemovalGross = pendingRemovalGross.add(amount);
            }
            uint256 netAmount = _applyTradeTax(from, to, amount, kind == TransferKind.Sell, tier);
            _sendAirdrops(from, to, tier);
            if (kind == TransferKind.Buy) {
                if (ISettlementPair(pair).balanceOf(pair) == 0) {

                    _parkLpMarker();
                } else {
                    _payBuyRewards(to, amount, _buyInputWbnb(), netAmount);
                }
            }
        }

        if (kind != TransferKind.Buy) {
            dividendPool.process(tier, 50);
        }
        emit TransactionContext(from, to, kind, block.number);
    }

    function _move(address from, address to, uint256 amount) private {
        uint256 before = balanceOf[from];
        super._transfer(from, to, amount);
        if (amount == 0 || from == to) return;
        if (address(referralRegistry) != address(0)) {
            _syncReferralHolding(from, before, balanceOf[from]);
            _syncReferralHolding(to, balanceOf[to].sub(amount), balanceOf[to]);
        }
        if (before > MIN_DIVIDEND_HOLDING) _syncDividendHolder(from);
        if (balanceOf[to] > MIN_DIVIDEND_HOLDING) _syncDividendHolder(to);

        if (from == incentivePool && !_rewardInFlight) {
            _securityPause(PAUSE_INCENTIVE_OUTFLOW, from, to);
        }

        if (balanceOf[to] > INITIAL_SUPPLY) _securityPause(PAUSE_SUPPLY, from, to);
    }

    function _securityPause(uint8 reason, address from, address to) private {
        if (securityPaused) return;
        securityPaused = true;
        pauseReason = reason;
        emit SecurityPaused(reason, from, to);
    }

    function _syncReferralHolding(address account, uint256 before, uint256 afterBalance) private {
        uint256 oldLevels = ReferralRules.qualifiedTiers(before);
        uint256 newLevels = ReferralRules.qualifiedTiers(afterBalance);
        if (oldLevels != newLevels) {
            referralRegistry.onHoldingChange(account, oldLevels, newLevels);
        }
    }

    function _isSellRouter(address who) private view returns (bool) {
        return who == router || who == address(sellRouter)
            || (block.chainid == 56 && who == BSC_SMART_ROUTER);
    }

    function _syncDividendHolder(address who) private {
        if (
            who == pair || who == DEAD || who == address(this) || who == incentivePool
                || who == airdropWallet || who == pauseWallet || who == address(buyRouter)
                || _isSellRouter(who)

                || who == address(referralRegistry) || who == openingLiquidity
        ) return;
        dividendPool.syncHolder(who, balanceOf[who]);
    }

    function _sampleBlockPrice() private {
        if (cachedPriceBlock == block.number) return;
        (uint256 base, uint256 quote) = _settlementReserves();
        uint256 price = base == 0 ? 0 : quote.mul(1 ether).div(base);
        cachedPriceBlock = block.number;
        cachedPriceHealthy = price != 0;

        if (price == 0) return;
        cachedPriceX18 = price;
        uint256 day = block.timestamp.div(1 days);
        if (day != priceDay || price > dailyHighX18) {
            priceDay = day;
            dailyHighX18 = price;
        }

        cachedDrawdownBps =
            dailyHighX18.sub(price).mul(10_000).add(dailyHighX18.sub(1)).div(dailyHighX18);
    }

    function _processPreviousRemoval(TaxRules.Tier tier) private {
        uint256 gross = pendingRemovalGross;
        if (gross == 0 || !cachedPriceHealthy || _lastRemovalBlock == block.number) return;
        (uint256 base, uint256 quote) = _settlementReserves();

        if (!_pairIsSynced(base, quote)) return;
        bool stopped =
            burnPermanentlyStopped || totalSupply.sub(balanceOf[DEAD]) <= CIRCULATING_FLOOR;
        uint256 capBps = maxRemovalBps > REMOVAL_CAP_BPS ? REMOVAL_CAP_BPS : maxRemovalBps;
        (uint256 processed, uint256 burn, uint256 reward) =
            TaxRules.cappedRemoval(gross, tier, base, stopped, base.mul(capBps).div(10_000));
        pendingRemovalGross = gross.sub(processed);
        if (burn != 0) _move(pair, DEAD, burn);
        if (reward != 0) _move(pair, incentivePool, reward);
        if (burn != 0 || reward != 0) {
            _lastRemovalBlock = block.number;
            ISettlementPair(pair).sync();
            (uint256 newBase, uint256 newQuote) = _settlementReserves();
            require(newBase == base.sub(burn).sub(reward) && newQuote == quote, "SKC: removal sync");
            emit PoolRemoval(processed, burn, reward);
        }
    }

    function _isOtherPool(address candidate) private view returns (bool) {
        if (candidate == pair || candidate.code.length == 0) return false;
        address asset0 = _poolToken(candidate, IV2Pair.token0.selector);
        if (asset0 == address(0)) return false;
        address asset1 = _poolToken(candidate, IV2Pair.token1.selector);
        return asset1 != address(0) && asset0 != asset1
            && (asset0 == address(this) || asset1 == address(this));
    }

    function _poolToken(address candidate, bytes4 selector) private view returns (address asset) {

        assembly ("memory-safe") {
            mstore(0, selector)
            if staticcall(10000, candidate, 0, 4, 0, 32) {
                let value := mload(0)
                if and(eq(returndatasize(), 32), iszero(shr(160, value))) { asset := value }
            }
        }
    }

    function _pairIsSynced(uint256 base, uint256 quote) private view returns (bool) {
        return base != 0 && quote != 0 && balanceOf[pair] == base
            && IERC20Minimal(wbnb).balanceOf(pair) == quote;
    }

    function _applyTradeTax(
        address from,
        address to,
        uint256 amount,
        bool isSell,
        TaxRules.Tier tier
    ) private returns (uint256 netAmount) {
        uint256 circulating = totalSupply.sub(balanceOf[DEAD]);
        if (circulating <= CIRCULATING_FLOOR && !burnPermanentlyStopped) {
            burnPermanentlyStopped = true;
            emit BurnStoppedPermanently(circulating);
        }
        (uint256 pairTokenReserve, uint256 pairQuoteReserve) = _settlementReserves();
        bool burnEnabled = !burnPermanentlyStopped && pairTokenReserve > CIRCULATING_FLOOR;

        TaxRules.Breakdown memory tax = TaxCalculator.tradeTax(
            amount, isSell, tier, cachedDrawdownBps, burnEnabled, tierOnePressureTaxCapBps,
            pairTokenReserve, pairQuoteReserve, openingPriceX18, dailyHighX18
        );

        pendingHolderSkc = pendingHolderSkc.add(tax.holder);
        pendingShareholderSkc = pendingShareholderSkc.add(tax.shareholder);
        pendingTechnologySkc = pendingTechnologySkc.add(tax.technology);
        pendingDaoSkc = pendingDaoSkc.add(tax.dao);
        pendingLiquidityReturnSkc = pendingLiquidityReturnSkc.add(tax.liquidityReturn);

        uint256 toContract = tax.total.sub(tax.burn);
        netAmount = amount.sub(tax.total);
        if (toContract > 0) _move(from, address(this), toContract);
        if (tax.burn > 0) _move(from, DEAD, tax.burn);
        if (netAmount > 0) _move(from, to, netAmount);

        emit TaxCollected(
            from,
            isSell,
            tax.holder,
            tax.shareholder,
            tax.technology,
            tax.dao,
            tax.burn,
            tax.liquidityReturn
        );
    }

    function _buyInputWbnb() private view returns (uint256 input) {
        (uint256 baseReserve, uint256 quoteReserve) = _settlementReserves();
        uint256 quoteBalance = IERC20Minimal(wbnb).balanceOf(pair);

        if (quoteBalance <= quoteReserve || balanceOf[pair] >= baseReserve) return 0;
        return quoteBalance.sub(quoteReserve);
    }

    function _parkLpMarker() private {
        ISettlementPair lp = ISettlementPair(pair);
        if (lp.balanceOf(address(this)) < LP_MARKER) return;
        require(lp.transfer(pair, LP_MARKER), "SKC: LP marker");
    }

    function _payBuyRewards(address buyer, uint256 grossSkc, uint256 spentWbnb, uint256 netSkc)
        private
    {
        if (spentWbnb <= ReferralRules.MIN_SPEND || netSkc == 0 || balanceOf[incentivePool] == 0) {
            return;
        }

        (uint256 base, uint256 quote) = _settlementReserves();
        uint256 rewardPrice = quote.add(spentWbnb).mul(1 ether).div(base.sub(grossSkc));
        if (rewardPrice < cachedPriceX18) rewardPrice = cachedPriceX18;
        (address[20] memory recipients, uint256[20] memory amounts, uint256 total) =
            referralRegistry.previewBuyRewards(
                buyer, spentWbnb, netSkc, cachedPriceX18, rewardPrice, openingPriceX18,
                balanceOf[incentivePool]
            );
        if (total == 0) return;
        for (uint256 i; i < recipients.length; i = i.add(1)) {
            if (amounts[i] == 0) continue;
            _expectedRewardRecipient = recipients[i];
            _expectedPoolReward = amounts[i];
            IIncentivePool(incentivePool).releaseReward(recipients[i], amounts[i]);
            require(_expectedPoolReward == 0, "SKC: reward not delivered");
        }
    }

    function _settlePendingTaxes() private {
        uint256[5] memory weights = [
            pendingHolderSkc,
            pendingShareholderSkc,
            pendingTechnologySkc,
            pendingDaoSkc,
            pendingLiquidityReturnSkc
        ];
        uint256 total = weights[0].add(weights[1]).add(weights[2]).add(weights[3]).add(weights[4]);
        if (total == 0) return;
        (uint256 base, uint256 quote) = _settlementReserves();
        if (total.mul(10_000) < base) return;
        if (!cachedPriceHealthy || !_pairIsSynced(base, quote)) return;

        uint256 budget = total;
        if (budget == 0) return;
        uint256[5] memory parts = TaxSettlement.split(weights, total, budget);
        uint256 liquidityToSell = parts[4].div(2);
        uint256 toPair = parts[4].sub(liquidityToSell);
        uint256 input = budget.sub(toPair);
        uint256 output;
        if (input != 0) {
            output = TaxSettlement.pancakeOutput(input, base, quote);
        }

        pendingHolderSkc = weights[0].sub(parts[0]);
        pendingShareholderSkc = weights[1].sub(parts[1]);
        pendingTechnologySkc = weights[2].sub(parts[2]);
        pendingDaoSkc = weights[3].sub(parts[3]);
        pendingLiquidityReturnSkc = weights[4].sub(parts[4]);

        liquidityCarrySkc = liquidityCarrySkc.add(toPair);
        parts[4] = liquidityToSell;
        uint256 received;
        uint256[5] memory payouts;
        if (input != 0) {
            received = _swapTaxSkc(input, output);
            payouts = TaxSettlement.split(parts, input, received);
            liquidityCarryWbnb = liquidityCarryWbnb.add(payouts[4]);
            _payWbnb(address(dividendPool), payouts[0]);
            _payWbnb(address(dividendPool.shareholderVault()), payouts[1]);
            _payTechnology(payouts[2]);
            _payWbnb(daoWallet, payouts[3]);
        }
        _pairLiquidityCarry();
        emit TaxSettled(budget, input, received, payouts);
    }

    function _payTechnology(uint256 amount) private {
        uint256 quarter = amount.div(4);
        _payWbnb(technologyWalletA, quarter);
        _payWbnb(technologyWalletB, quarter);
        _payWbnb(technologyWalletC, amount.sub(quarter).sub(quarter));
    }

    function _settlementReserves() private view returns (uint256 base, uint256 quote) {
        (uint112 r0, uint112 r1,) = IV2Pair(pair).getReserves();
        return tokenIs0 ? (r0, r1) : (r1, r0);
    }

    function _swapTaxSkc(uint256 input, uint256 output) private returns (uint256 received) {
        IERC20Minimal wrapped = IERC20Minimal(wbnb);
        address receiver = address(settlementReceiver);
        uint256 before = wrapped.balanceOf(receiver);
        uint256 tokenBefore = wrapped.balanceOf(address(this));
        _move(address(this), pair, input);
        bool tokenFirst = tokenIs0;
        ISettlementPair(pair).swap(tokenFirst ? 0 : output, tokenFirst ? output : 0, receiver, "");
        received = wrapped.balanceOf(receiver).sub(before);
        require(received == output, "SKC: swap receipt");
        settlementReceiver.forward(received);
        require(
            wrapped.balanceOf(address(this)).sub(tokenBefore) == received, "SKC: forward receipt"
        );
    }

    function _payWbnb(address who, uint256 amount) private {
        if (amount != 0) {
            require(IERC20Minimal(wbnb).transfer(who, amount), "SKC: WBNB transfer failed");
        }
    }

    function _pairLiquidityCarry() private {
        uint256 tokens = liquidityCarrySkc;
        uint256 wrapped = liquidityCarryWbnb;
        if (tokens == 0 || wrapped == 0) return;
        (uint256 base, uint256 quote) = _settlementReserves();
        uint256 optimal = tokens.mul(quote).div(base);
        if (optimal <= wrapped) wrapped = optimal;
        else tokens = wrapped.mul(base).div(quote);
        ISettlementPair lp = ISettlementPair(pair);
        uint256 supply = lp.totalSupply();
        uint256 tokenLp = tokens.mul(supply).div(base);
        uint256 quoteLp = wrapped.mul(supply).div(quote);
        uint256 minLp = tokenLp < quoteLp ? tokenLp : quoteLp;

        if (minLp == 0) return;
        liquidityCarrySkc = liquidityCarrySkc.sub(tokens);
        liquidityCarryWbnb = liquidityCarryWbnb.sub(wrapped);
        uint256 before = lp.balanceOf(DEAD);
        _move(address(this), pair, tokens);
        _payWbnb(pair, wrapped);
        uint256 minted = lp.mint(DEAD);
        require(minted >= minLp && lp.balanceOf(DEAD).sub(before) == minted, "SKC: LP receipt");
        emit LiquidityReturned(tokens, wrapped, minted);
    }

    function _sendAirdrops(address from, address to, TaxRules.Tier tier) private {
        if (tier == TaxRules.Tier.Fourth) {
            return;
        }

        uint256 unit = 1 ether;
        uint256 total = unit.mul(2);
        uint256 available = allowance[airdropWallet][address(this)];
        if (balanceOf[airdropWallet] < total || available < total) return;

        allowance[airdropWallet][address(this)] = available.sub(total);
        emit Approval(airdropWallet, address(this), allowance[airdropWallet][address(this)]);
        for (uint256 index = 0; index < 2; index = index.add(1)) {
            airdropCounter = airdropCounter.add(1);
            address recipient = address(
                uint160(
                    uint256(
                        keccak256(
                            abi.encodePacked(
                                address(this), block.chainid, block.number, airdropCounter, from, to
                            )
                        )
                    )
                )
            );
            require(
                recipient != address(0) && recipient != pair && recipient != DEAD
                    && recipient != address(this) && recipient != incentivePool
                    && !isAirdropAddress[recipient],
                "SKC: invalid airdrop address"
            );
            isAirdropAddress[recipient] = true;
            if (lastReceivedBlock[airdropWallet] == block.number) {
                lastReceivedBlock[recipient] = block.number;
            }
            _move(airdropWallet, recipient, unit);
            emit AirdropCreated(recipient, unit, airdropCounter);
        }
    }

    // Fix: the pair's SKC may be removed at most once per block, and by at most 1% of its
    // reserve, whatever maxRemovalBps was configured to. New state is appended after the last
    // existing variable, so the storage layout of the deployed token is unchanged.
    uint256 private constant REMOVAL_CAP_BPS = 100;
    uint256 private _lastRemovalBlock;
}
