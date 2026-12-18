// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title GDCToken
/// @notice GDC 代币合约（瘦身版）。职责边界：
///         1) 24 亿固定总量、一次性铸造、不可增发；
///         2) 销毁 = 转入黑洞 0xdEaD（totalSupply 不变）；
///         3) 普通用户禁买；单主池、30 秒冷却、10% 单笔上限、黑白名单；
///         4) 卖出识别：30% 归卖家 / 70% 税换 BNB 并回流加池，推荐与节点奖交给 Main 即时发放；
///         5) 0.13 GDC 绑定推荐，统一写回外部 R.sol（Referrals）关系合约。
///         6) 非零转账在满 24 小时后自动尝试每日通缩，分红 GDC 转主业务合约并通知。
///         7) 第一阶段扣税卖出额外从主池抽取不超过卖出量的 GDC：85% 黑洞、15% 奖励账户。
/// @dev 入金、算力、分红发放与资格、代投、迁移在 GDCMain 主业务合约。

// ---------------------------------------------------------------------------
// 接口
// ---------------------------------------------------------------------------

interface IERC20 {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

interface IReferrals {
    function bindReferralByDealer(address referral, address user) external;
    function isBindReferral(address account) external view returns (bool);
    function getReferrals(address account, uint256 num) external view returns (address[] memory);
}

interface IUniswapV2Factory {
    function createPair(address tokenA, address tokenB) external returns (address pair);
}

interface IUniswapV2Router02 {
    function factory() external pure returns (address);
    function WETH() external pure returns (address);
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    ) external payable returns (uint256 amountToken, uint256 amountETH, uint256 liquidity);
}

interface IUniswapV2Pair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
    function sync() external;
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
}

/// @dev 主业务合约的每日燃烧通知与卖出奖励入口
interface IGDCMain {
    function onDailyDeflation(uint256 round, uint256 rewardAmount) external;
    function onSellRewards(address seller, uint256 referralBNB, uint256 nodeBNB) external payable;
    function onReserveDividend(uint256 amount) external;
    /// @notice 主业务合约登记的入金区块；用于「入金与卖出共用同区块额度」。
    function lastDepositBlock(address account) external view returns (uint256);
}

interface IGDCReserveDistributor {
    function gdc() external view returns (address);
    function controller() external view returns (address);
    function companyAccount() external view returns (address);
    function dividendReceiver() external view returns (address);
    function distribute(uint256 requestedAmount)
        external
        returns (uint256 actualAmount, uint256 companyAmount, uint256 dividendAmount);
}

// ---------------------------------------------------------------------------
// 基础 ERC20（自包含，不依赖 OpenZeppelin）
// ---------------------------------------------------------------------------

abstract contract ERC20 is IERC20 {
    error ERC20_ERROR();

    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;
    uint256 private _totalSupply;

    function totalSupply() public view override returns (uint256) {
        return _totalSupply;
    }

    function balanceOf(address account) public view override returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 value) public virtual override returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) public override returns (bool) {
        _approve(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) public virtual override returns (bool) {
        _spendAllowance(from, msg.sender, value);
        _transfer(from, to, value);
        return true;
    }

    function allowance(address owner, address spender) public view override returns (uint256) {
        return _allowances[owner][spender];
    }

    /// @dev 带业务逻辑的转账（子类覆写）
    function _transfer(address from, address to, uint256 value) internal virtual {
        _rawTransfer(from, to, value);
    }

    /// @dev 纯余额划转，不触发任何钩子
    function _rawTransfer(address from, address to, uint256 value) internal {
        if (from == address(0)) revert ERC20_ERROR();
        if (to == address(0)) revert ERC20_ERROR();

        uint256 fromBalance = _balances[from];
        if (fromBalance < value) revert ERC20_ERROR();
        unchecked {
            _balances[from] = fromBalance - value;
            _balances[to] += value;
        }
        emit Transfer(from, to, value);
    }

    function _approve(address owner, address spender, uint256 value) internal {
        if (owner == address(0)) revert ERC20_ERROR();
        if (spender == address(0)) revert ERC20_ERROR();
        _allowances[owner][spender] = value;
        emit Approval(owner, spender, value);
    }

    function _spendAllowance(address owner, address spender, uint256 value) internal virtual {
        uint256 currentAllowance = _allowances[owner][spender];
        if (currentAllowance != type(uint256).max) {
            if (currentAllowance < value) revert ERC20_ERROR();
            unchecked {
                _approve(owner, spender, currentAllowance - value);
            }
        }
    }

    /// @dev 一次性铸造入口：只在构造函数里调用一次
    function _mint(address account, uint256 value) internal {
        if (account == address(0)) revert ERC20_ERROR();
        _totalSupply += value;
        unchecked {
            _balances[account] += value;
        }
        emit Transfer(address(0), account, value);
    }
}

// ---------------------------------------------------------------------------
// Ownable
// ---------------------------------------------------------------------------

abstract contract Ownable {
    error OWNABLE_ERROR();

    address private _owner;

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert OWNABLE_ERROR();
        _owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    modifier onlyOwner() {
        if (msg.sender != _owner) revert OWNABLE_ERROR();
        _;
    }

    function owner() public view returns (address) {
        return _owner;
    }

    function transferOwnership(address newOwner) public onlyOwner {
        if (newOwner == address(0)) revert OWNABLE_ERROR();
        address oldOwner = _owner;
        _owner = newOwner;
        emit OwnershipTransferred(oldOwner, newOwner);
    }
}

// ---------------------------------------------------------------------------
// GDC 代币
// ---------------------------------------------------------------------------

contract GDCToken is ERC20, Ownable {
    error BuyingProhibited();
    error InvalidWBNB();
    error InvalidReferrals();
    error InvalidNodeReserve();
    error InvalidOperation();
    error InvalidLiquidity();
    error InvalidListAccount();
    error Blacklisted(address account);
    error UnsupportedPool(address pool);
    error ContractTraderNotAllowed();
    error SameBlockTrade();
    error SellCooldown(uint256 availableAt);
    error SellLimitExceeded(uint256 maximum);
    error InvalidStage();
    error DeflationDisabled();
    error DeflationTooEarly(uint256 availableAt);
    error NoDeflationAvailable();
    error DeflationInProgress();
    error InvalidDeflationReceiver();
    error InvalidRewardAccount();
    error InvalidCompanyAccount();
    error SellAccountsNotSet();
    error SellDistributionInProgress();
    error InvalidDepositContract();
    error InvalidReserveDistributor();
    error OnlySelf();

    uint256 private constant DEPLOYER_SUPPLY = 2_000_000_000 ether;  // 20 亿部署者
    uint256 private constant NODE_RESERVE_SUPPLY = 300_000_000 ether; // 3 亿节点储备
    uint256 private constant OPERATION_SUPPLY = 100_000_000 ether;    // 1 亿运营
    uint256 private constant BASE_PERCENT = 10_000;
    uint256 private constant SELL_USER_PERCENT = 3_000;          // 卖出 30% 归卖家
    uint256 private constant SELL_COMPANY_BPS = 1_500;           // 卖出 15% 公司统筹（占整笔）
    uint256 private constant SELL_EXTRA_REWARD_BPS = 1_500;      // 阶段一额外抽池的 15% GDC 给奖励账户
    uint256 private constant LP_RATIO = 55;                      // 剩余 55% 里回流加池
    uint256 private constant REFERRAL_RATIO = 26;                // 剩余 55% 里推荐奖
    uint256 private constant NODE_RATIO = 15;                    // 剩余 55% 里节点奖
    uint256 private constant BNB_PAYOUT_GAS = 50_000;
    uint256 private constant BIND_AMOUNT = 0.13 ether;           // 0.13 GDC 绑定推荐

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 public constant TRADE_COOLDOWN = 30 seconds;
    uint256 public constant MAX_SELL_BPS = 1_000; // 扣税前卖出量 <= 主池 GDC 储备 10%
    uint256 public constant DEFLATION_INTERVAL = 1 days;
    uint256 public constant LP_MIN_BALANCE = 21_000_000 ether;

    /// @notice 卖出税 2.2% 与阶段一额外抽出 15% GDC 的奖励账户，owner 可设置。
    address public rewardAccount;

    /// @notice 卖出税 15% 公司统筹、未发推荐/节点剩余等的公司账户，owner 可设置。
    address public companyAccount;

    /// @notice 入金/业务合约：自动纳入交易白名单，可买入、卖出、加池且不扣税；owner 可设置并可更改。
    address public depositContract;

    /// @notice 主池达到 2100 万后，按卖出量分配预留 GDC 的独立合约；零地址表示暂停该模式。
    address public reserveDistributor;
    uint8 public currentStage = 1;
    uint256 public stage1Rounds;
    uint256 public deflationCount;
    uint256 public lastTriggerTime;
    bool private _deflationExecuting;
    bool private _swapping;

    // BSC 主网：PancakeSwap V2 Router / Wrapped BNB，部署时无需传入。
    address public constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address public constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    IReferrals public immutable referrals;

    /// @notice 节点储备地址与运营地址，部署时写入并可公开查询。
    address public immutable nodeReserve;
    address public immutable operationAccount;

    /// @notice GDC/WBNB 交易池（构造函数里由 Router 工厂创建）
    address public immutable pair;

    // 交易白名单不是 owner 权限；不自动授予部署者、Router 或主业务合约。
    mapping(address => bool) public transferWhitelist;
    mapping(address => bool) public blacklist;
    mapping(address => bool) public restrictedPools;
    mapping(address => uint256) public lastInboundAt;
    mapping(address => uint256) public lastSellAt;
    mapping(address => uint256) public lastTradeBlock;
    mapping(address => uint256) public totalSold;
    mapping(address => bool) private _hasTraded;

    event SellTaxForwarded(address indexed seller, uint256 totalAmount, uint256 taxAmount);
    event ReferralBound(address indexed user, address indexed referrer);
    event LiquidityInitialized(uint256 gdcAmount, uint256 bnbAmount, uint256 lpAmount);
    event TransferWhitelistUpdated(address indexed account, bool enabled);
    event BlacklistUpdated(address indexed account, bool enabled);
    event RestrictedPoolUpdated(address indexed pool, bool enabled);
    event StageUpdated(uint8 previousStage, uint8 currentStage);
    event RewardAccountUpdated(address indexed previousAccount, address indexed newAccount);
    event CompanyAccountUpdated(address indexed previousAccount, address indexed newAccount);
    event DepositContractUpdated(address indexed previousContract, address indexed newContract);
    event ReserveDistributorUpdated(address indexed previousDistributor, address indexed newDistributor);
    event SellDistributed(address indexed seller, uint256 totalAmount, uint256 taxAmount);
    event SellRewardsForwarded(address indexed seller, address indexed main, uint256 referralBNB, uint256 nodeBNB);
    event SellExtraDeflation(address indexed seller, uint256 sellAmount, uint256 burnAmount, uint256 rewardAmount);
    event ReserveFloorDistribution(
        address indexed seller,
        uint256 requestedAmount,
        uint256 actualAmount,
        uint256 companyAmount,
        uint256 dividendAmount
    );
    event BnbPayoutFallback(address indexed to, uint256 amount);
    event LpLocked(address indexed seller, uint256 lockedLp);
    event DailyDeflation(
        address indexed operator, uint8 indexed stage, uint256 indexed round,
        uint256 plannedAmount, uint256 burnAmount, uint256 rewardAmount, address rewardReceiver
    );

    constructor(address referrals_, address nodeReserve_, address operation_) ERC20() Ownable(msg.sender) {
        if (referrals_ == address(0)) revert InvalidReferrals();
        if (nodeReserve_ == address(0)) revert InvalidNodeReserve();
        if (operation_ == address(0)) revert InvalidOperation();

        referrals = IReferrals(referrals_);
        nodeReserve = nodeReserve_;
        operationAccount = operation_;

        if (IUniswapV2Router02(ROUTER).WETH() != WBNB) revert InvalidWBNB();
        pair = IUniswapV2Factory(IUniswapV2Router02(ROUTER).factory()).createPair(address(this), WBNB);

        // 合约自身代币授权给 Router，供 initializeLiquidity 使用
        _approve(address(this), ROUTER, type(uint256).max);

        // 一次性铸造 24 亿，分三份：20 亿部署者、3 亿节点储备、1 亿运营
        _mint(msg.sender, DEPLOYER_SUPPLY);
        _mint(nodeReserve, NODE_RESERVE_SUPPLY);
        _mint(operationAccount, OPERATION_SUPPLY);
        lastTriggerTime = block.timestamp;
    }

    function decimals() public pure returns (uint8) { return 18; }
    function name() public pure returns (string memory) { return "GDC"; }
    function symbol() public pure returns (string memory) { return "GDC"; }

    /// @notice 设置卖出税 / 阶段一额外抽出的奖励账户，可后续由 owner 调整。
    function setRewardAccount(address account) external onlyOwner {
        if (_swapping) revert SellDistributionInProgress();
        if (account == address(0) || account == DEAD || account == address(this) ||
            account == ROUTER || isLiquidityPool(account)) revert InvalidRewardAccount();
        _checkBlacklist(account);
        address previous = rewardAccount;
        rewardAccount = account;
        emit RewardAccountUpdated(previous, account);
    }

    /// @notice 设置公司统筹账户，可后续由 owner 调整。
    function setCompanyAccount(address account) external onlyOwner {
        if (_swapping) revert SellDistributionInProgress();
        if (account == address(0) || account == DEAD || account == address(this) ||
            account == ROUTER || isLiquidityPool(account)) revert InvalidCompanyAccount();
        _checkBlacklist(account);
        address previous = companyAccount;
        companyAccount = account;
        emit CompanyAccountUpdated(previous, account);
    }

    /// @notice 设置入金/业务合约：自动纳入交易白名单，可买入、卖出、加池且不扣税；可重复调用更改。
    function setDepositContract(address account) external onlyOwner {
        if (_swapping) revert SellDistributionInProgress();
        if (account == address(0) || account.code.length == 0 ||
            account == DEAD || account == address(this) || account == ROUTER ||
            account == WBNB || account == address(referrals) ||
            account == nodeReserve || account == operationAccount || account == pair ||
            isLiquidityPool(account)) revert InvalidDepositContract();
        _checkBlacklist(account);

        address previous = depositContract;
        if (previous != address(0) && previous != account && transferWhitelist[previous]) {
            // 更换入金合约时，收回旧合约的交易豁免，避免权限残留。
            transferWhitelist[previous] = false;
            emit TransferWhitelistUpdated(previous, false);
        }

        depositContract = account;
        if (blacklist[account]) {
            blacklist[account] = false;
            emit BlacklistUpdated(account, false);
        }
        if (!transferWhitelist[account]) {
            transferWhitelist[account] = true;
            emit TransferWhitelistUpdated(account, true);
        }
        emit DepositContractUpdated(previous, account);
    }

    /// @notice 设置/暂停 2100 万池底后的预留分发合约；传零地址可暂停。
    function setReserveDistributor(address distributor) external onlyOwner {
        if (_swapping) revert SellDistributionInProgress();
        if (distributor != address(0)) {
            if (distributor.code.length == 0) revert InvalidReserveDistributor();
            IGDCReserveDistributor reserve = IGDCReserveDistributor(distributor);
            if (
                reserve.gdc() != address(this) ||
                reserve.controller() != address(this) ||
                reserve.companyAccount() != companyAccount ||
                reserve.dividendReceiver() != depositContract
            ) revert InvalidReserveDistributor();
        }
        address previous = reserveDistributor;
        reserveDistributor = distributor;
        emit ReserveDistributorUpdated(previous, distributor);
    }

    /// @notice 1 = 主池实时 GDC 储备 1%；3 = 暂停每日通缩。阶段 2 已移除。
    function setCurrentStage(uint8 stage) external onlyOwner {
        if (_swapping) revert SellDistributionInProgress();
        if (_deflationExecuting) revert DeflationInProgress();
        if (stage != 1 && stage != 3) revert InvalidStage();
        uint8 previous = currentStage;
        currentStage = stage;
        emit StageUpdated(previous, stage);
    }

    /// @dev 只供本合约在转账钩子中外部自调用，以便自动燃烧失败时不阻断用户转账。
    function executeAutomaticDailyDeflation(address operator) external {
        if (msg.sender != address(this)) revert OnlySelf();
        _executeDailyDeflation(operator);
    }

    function _executeDailyDeflation(address operator) internal {
        if (_swapping) revert SellDistributionInProgress();
        if (_deflationExecuting) revert DeflationInProgress();
        if (currentStage == 3) revert DeflationDisabled();
        // 每日燃烧分红 GDC 直接转入主业务合约（depositContract），并回调通知当轮额度。
        address receiver = depositContract;
        if (receiver == address(0) || isLiquidityPool(receiver)) revert InvalidDeflationReceiver();
        _checkBlacklist(receiver);
        uint256 availableAt = lastTriggerTime + DEFLATION_INTERVAL;
        if (block.timestamp < availableAt) revert DeflationTooEarly(availableAt);

        (uint112 r0, uint112 r1, ) = IUniswapV2Pair(pair).getReserves();
        uint256 reserve = IUniswapV2Pair(pair).token0() == address(this) ? r0 : r1;
        // 同时受记录储备和真实余额约束，保留原有 2100 万池底保护。
        uint256 poolBalance = balanceOf(pair);
        if (poolBalance < reserve) reserve = poolBalance;
        // 唯一通缩阶段按主池实时 GDC 储备的 1%。
        uint256 planned = reserve / 100;
        uint256 available = reserve > LP_MIN_BALANCE ? reserve - LP_MIN_BALANCE : 0;
        uint256 actual = planned < available ? planned : available;
        if (actual == 0) revert NoDeflationAvailable();

        _deflationExecuting = true;
        stage1Rounds++;
        uint256 burnBps = 5000;
        if (stage1Rounds <= 60) burnBps = 9000;
        else if (stage1Rounds <= 120) burnBps = 8000;
        else if (stage1Rounds <= 180) burnBps = 7000;
        else if (stage1Rounds <= 240) burnBps = 6000;
        uint256 rewardAmount = actual * (BASE_PERCENT - burnBps) / BASE_PERCENT;
        uint256 burnAmount = actual - rewardAmount;
        lastTriggerTime = block.timestamp;
        deflationCount++;
        _rawTransfer(pair, DEAD, burnAmount);
        _rawTransfer(pair, receiver, rewardAmount);
        if (rewardAmount > 0 && !_isProtocolRecipient(receiver)) lastInboundAt[receiver] = block.timestamp;
        IUniswapV2Pair(pair).sync();
        // 通知主业务合约：当轮已转入的分红 GDC 额度；失败则整笔回滚。
        IGDCMain(receiver).onDailyDeflation(deflationCount, rewardAmount);
        emit DailyDeflation(operator, currentStage, deflationCount, planned, burnAmount, rewardAmount, receiver);
        _deflationExecuting = false;
    }

    /// @dev 满 24 小时后的第一笔非零转账尝试执行；失败不影响原转账，下一笔会再次尝试。
    function _tryAutomaticDailyDeflation(address operator) internal {
        if (
            _swapping || _deflationExecuting || currentStage == 3 ||
            block.timestamp < lastTriggerTime + DEFLATION_INTERVAL
        ) return;

        address receiver = depositContract;
        if (
            receiver == address(0) || receiver.code.length == 0 ||
            blacklist[receiver] || isLiquidityPool(receiver) ||
            _mainPoolGdcReserve() <= LP_MIN_BALANCE
        ) return;

        try this.executeAutomaticDailyDeflation(operator) {} catch {}
    }

    function setTransferWhitelist(address account, bool enabled) external onlyOwner {
        _validateListAccount(account);
        transferWhitelist[account] = enabled;
        // 黑白名单互斥，最后一次启用的名单生效。
        if (enabled && blacklist[account]) {
            blacklist[account] = false;
            emit BlacklistUpdated(account, false);
        }
        emit TransferWhitelistUpdated(account, enabled);
    }

    function setBlacklist(address account, bool enabled) external onlyOwner {
        _validateListAccount(account);
        blacklist[account] = enabled;
        if (enabled && transferWhitelist[account]) {
            transferWhitelist[account] = false;
            emit TransferWhitelistUpdated(account, false);
        }
        emit BlacklistUpdated(account, enabled);
    }

    /// @notice 补充标记不提供 token0/token1 接口的非标准池。
    function setRestrictedPool(address pool_, bool enabled) external onlyOwner {
        _validateListAccount(pool_);
        if (pool_.code.length == 0) revert InvalidListAccount();
        restrictedPools[pool_] = enabled;
        emit RestrictedPoolUpdated(pool_, enabled);
    }

    function _validateListAccount(address account) internal view {
        if (account == address(0) || account == address(this) ||
            account == pair || account == ROUTER || account == WBNB || account == DEAD ||
            account == address(referrals)) revert InvalidListAccount();
    }

    function _checkBlacklist(address account) internal view {
        if (blacklist[account]) revert Blacklisted(account);
    }

    function _enforceActorAndBlock(address actor) internal {
        if (!transferWhitelist[actor]) {
            // 不使用 code.length 排除委托账户；智能合约钱包需加入白名单。
            if (actor != tx.origin) revert ContractTraderNotAllowed();
            if (_hasTraded[tx.origin] && lastTradeBlock[tx.origin] == block.number) revert SameBlockTrade();
            // 入金与卖出共用同一区块额度（需求 7.3）：入金在 Main 登记，这里只读校验。
            if (_depositedInBlock(tx.origin)) revert SameBlockTrade();
        }
        _hasTraded[tx.origin] = true;
        lastTradeBlock[tx.origin] = block.number;
    }

    /// @dev 容错只读：Main 未接好或不是主业务合约时，按「本区块没有入金」处理。
    function _depositedInBlock(address account) internal view returns (bool) {
        address main = depositContract;
        if (main == address(0)) return false;
        (bool ok, bytes memory data) = main.staticcall(
            abi.encodeWithSelector(IGDCMain.lastDepositBlock.selector, account)
        );
        return ok && data.length == 32 && abi.decode(data, (uint256)) == block.number;
    }

    /// @dev 限制 staticcall 的 gas 和返回长度，兼容 V2/V3 的 token0/token1 接口。
    function _readPoolToken(address candidate, bytes4 selector) internal view returns (address result) {
        bytes memory data = abi.encodeWithSelector(selector);
        assembly ("memory-safe") {
            let out := mload(0x40)
            mstore(out, 0)
            let ok := staticcall(30000, candidate, add(data, 32), mload(data), out, 32)
            if and(ok, eq(returndatasize(), 32)) {
                let value := mload(out)
                if iszero(shr(160, value)) { result := value }
            }
        }
    }

    function isLiquidityPool(address candidate) public view returns (bool) {
        if (candidate == pair || restrictedPools[candidate]) return true;
        if (candidate.code.length == 0) return false;
        return _readPoolToken(candidate, bytes4(keccak256("token0()"))) == address(this)
            || _readPoolToken(candidate, bytes4(keccak256("token1()"))) == address(this);
    }

    function maxSellAmount() public view returns (uint256) {
        (uint112 reserve0, uint112 reserve1, ) = IUniswapV2Pair(pair).getReserves();
        uint256 reserve = IUniswapV2Pair(pair).token0() == address(this) ? reserve0 : reserve1;
        return reserve * MAX_SELL_BPS / BASE_PERCENT;
    }

    function _isValidReferrer(address account) internal view returns (bool) {
        return account != address(0)
            && account != pair
            && account != address(this)
            && account != ROUTER
            && account != address(referrals)
            && account != DEAD;
    }

    /// @dev 协议收款地址；交易白名单的买入豁免在转账钩子中单独判断。
    function _isProtocolRecipient(address account) internal view returns (bool) {
        return account == DEAD || account == address(this);
    }

    // -----------------------------------------------------------------------
    // 转账钩子：禁买 + 推荐绑定 + 卖出识别
    // -----------------------------------------------------------------------

    function _transfer(address from, address to, uint256 amount) internal override {
        _checkBlacklist(from);
        _checkBlacklist(to);
        _checkBlacklist(msg.sender);
        _checkBlacklist(tx.origin);

        bool fromPool = isLiquidityPool(from);
        bool toPool = isLiquidityPool(to);
        // 以实际买家/卖家判断豁免，不能借 Router 或交易池的白名单替用户放行。
        bool exempt = fromPool ? transferWhitelist[to]
            : toPool ? transferWhitelist[from]
            : transferWhitelist[from] || transferWhitelist[to];
        if (!exempt) {
            if (fromPool && from != pair) revert UnsupportedPool(from);
            if (toPool && to != pair) revert UnsupportedPool(to);
            if (from == pair && !_isProtocolRecipient(to)) revert BuyingProhibited();
            if (from == ROUTER) revert BuyingProhibited();
        }
        if (amount == 0) {
            _rawTransfer(from, to, 0);
            return;
        }

        _tryAutomaticDailyDeflation(from);

        // 转 0.13 GDC 绑定推荐：由本合约以 dealer 身份写回 R.sol
        if (
            amount == BIND_AMOUNT &&
            from == tx.origin &&
            to != pair &&
            to != address(this) &&
            _isValidReferrer(to)
        ) {
            _tryBindReferral(from, to);
        }

        // 卖出识别：转入交易池即扣税（30% 归卖家，70% 在合约内换 BNB 分账）
        if (toPool && from != address(this)) {
            // 发奖回调期间也禁止白名单账户嵌套卖出，Token 自身换币/加池仍可执行。
            if (_swapping) revert SellDistributionInProgress();
            _enforceActorAndBlock(from);
            if (!exempt) {
                uint256 latest = lastInboundAt[from] > lastSellAt[from] ? lastInboundAt[from] : lastSellAt[from];
                if (latest != 0 && block.timestamp < latest + TRADE_COOLDOWN) revert SellCooldown(latest + TRADE_COOLDOWN);
                uint256 maximum = maxSellAmount();
                if (amount > maximum) revert SellLimitExceeded(maximum);
            }
            // 在外部回调之前记录；交易失败时状态与整笔交易一起回滚。
            lastSellAt[from] = block.timestamp;
            if (exempt) {
                _rawTransfer(from, to, amount);
                return;
            }
            // 必须在本次卖出的内部换币/加池/最终转入前固定模式，避免余额变化导致模式反复开关。
            bool reserveFloorMode = reserveDistributor != address(0) && _mainPoolGdcReserve() <= LP_MIN_BALANCE;
            uint256 userAmount = (amount * SELL_USER_PERCENT) / BASE_PERCENT;
            uint256 taxAmount = amount - userAmount;

            // 记录扣税卖出的全额，供主合约做分红资格「达标卖出」判定；白名单卖出不计入。
            totalSold[from] += amount;

            // 70% 税留在代币合约内，统一换 BNB 分账并回流加池
            _rawTransfer(from, address(this), taxAmount);
            emit SellTaxForwarded(from, amount, taxAmount);
            _distributeSellTax(from, amount, taxAmount, reserveFloorMode);

            amount = userAmount;
        }

        _rawTransfer(from, to, amount);
        if (!toPool && !_isProtocolRecipient(to)) lastInboundAt[to] = block.timestamp;
    }

    function _tryBindReferral(address user, address referrer) internal {
        if (referrals.isBindReferral(user)) return;
        try referrals.bindReferralByDealer(referrer, user) {
            emit ReferralBound(user, referrer);
        } catch {}
    }

    // -----------------------------------------------------------------------
    // 卖出税换币、加池与分账；推荐/节点 BNB 由 Main 即时发放
    // -----------------------------------------------------------------------

    /// @notice 接收 Router 换币与加池退款返回的 BNB；仅在分账期间产生。
    receive() external payable {}

    function _distributeSellTax(
        address seller,
        uint256 totalAmount,
        uint256 taxGdc,
        bool reserveFloorMode
    ) internal {
        if (_swapping) revert SellDistributionInProgress();
        if (companyAccount == address(0) || rewardAccount == address(0)) revert SellAccountsNotSet();
        address main = depositContract;
        if (main.code.length == 0) revert InvalidDepositContract();
        _swapping = true;

        uint256 companyGW = (totalAmount * SELL_COMPANY_BPS) / BASE_PERCENT; // 整笔卖出 15%
        uint256 depositGW = taxGdc - companyGW;                                  // 剩余 55%

        uint256 lpGW = (depositGW * LP_RATIO) / 100;
        uint256 refGW = (depositGW * REFERRAL_RATIO) / 100;
        uint256 nodeGW = (depositGW * NODE_RATIO) / 100;
        uint256 awardGW = depositGW - lpGW - refGW - nodeGW;

        uint256 lpKeepGW = lpGW / 2;
        uint256 lpSwapGW = lpGW - lpKeepGW;

        uint256 swapTotal = companyGW + refGW + nodeGW + awardGW + lpSwapGW;
        uint256 bnbGot = _swapGdcForEth(swapTotal);

        uint256 companyBNB = swapTotal > 0 ? (bnbGot * companyGW) / swapTotal : 0;
        uint256 refBNB = swapTotal > 0 ? (bnbGot * refGW) / swapTotal : 0;
        uint256 nodeBNB = swapTotal > 0 ? (bnbGot * nodeGW) / swapTotal : 0;
        uint256 awardBNB = swapTotal > 0 ? (bnbGot * awardGW) / swapTotal : 0;
        uint256 lpBNB = bnbGot - companyBNB - refBNB - nodeBNB - awardBNB;

        if (lpBNB > 0 && lpKeepGW > 0) {
            (uint256 minted, uint256 ethUsed) = _addLiquidityEth(lpBNB, lpKeepGW);
            _lockLp(minted, seller);
            uint256 ethLeftover = lpBNB - ethUsed;
            if (ethLeftover > 0) _sendBNB(companyAccount, ethLeftover);
        }

        // 加池若未用尽 GDC，剩余部分一并归还主池并同步，避免资金沉淀在代币合约。
        uint256 leftoverGdc = balanceOf(address(this));
        if (leftoverGdc > 0) {
            _rawTransfer(address(this), pair, leftoverGdc);
            IUniswapV2Pair(pair).sync();
        }

        _sendBNB(companyAccount, companyBNB);
        _sendBNB(rewardAccount, awardBNB);

        // 此时内部换币、加池和 BNB 发奖均已完成，但外层 Router 尚未收到卖家 30% 的输入。
        // 必须先抽池并 sync，再由 _transfer 转入 userAmount，保留 Router 计算实际输入的余额差。
        if (reserveFloorMode) {
            _applyReserveFloorDistribution(seller, totalAmount);
        } else {
            _applySellExtraDeflation(seller, totalAmount);
        }

        // Referral payouts call the seller's upline addresses. Pay them only after the burn
        // above has synced the pair, so no upline code can move the reserves that burn reads.
        // 独立入口携带本次奖励资金，不触发 Main.receive 的入金逻辑。
        // Main 失败时整笔卖出回滚，不能吞掉错误后把应发奖励改给公司。
        IGDCMain(main).onSellRewards{value: refBNB + nodeBNB}(seller, refBNB, nodeBNB);
        emit SellRewardsForwarded(seller, main, refBNB, nodeBNB);

        emit SellDistributed(seller, totalAmount, taxGdc);
        _swapping = false;
    }

    /// @dev 与本次卖出原子执行；不推进每日通缩账本/轮次，不向 Main 登记 GDC 分红。
    ///      抽池时始终保留 LP_MIN_BALANCE；可抽不足时只抽可用部分，零可用不阻断卖出。
    function _applySellExtraDeflation(address seller, uint256 sellAmount) internal {
        if (currentStage != 1) return;
        (uint112 r0, uint112 r1,) = IUniswapV2Pair(pair).getReserves();
        uint256 reserve = IUniswapV2Pair(pair).token0() == address(this) ? r0 : r1;
        uint256 poolBalance = balanceOf(pair);
        if (poolBalance < reserve) reserve = poolBalance;
        uint256 available = reserve > LP_MIN_BALANCE ? reserve - LP_MIN_BALANCE : 0;
        uint256 actual = sellAmount < available ? sellAmount : available;
        if (actual == 0) return;

        // 15% 向下取整，其余（含尾差）全部进入黑洞。
        uint256 rewardAmount = actual * SELL_EXTRA_REWARD_BPS / BASE_PERCENT;
        uint256 burnAmount = actual - rewardAmount;
        _rawTransfer(pair, DEAD, burnAmount);
        if (rewardAmount > 0) {
            _checkBlacklist(rewardAccount);
            _rawTransfer(pair, rewardAccount, rewardAmount);
            lastInboundAt[rewardAccount] = block.timestamp;
        }
        IUniswapV2Pair(pair).sync();
        emit SellExtraDeflation(seller, sellAmount, burnAmount, rewardAmount);
    }

    /// @dev 主池在卖出开始前已到/低于 2100 万时启用。
    ///      预留合约实际分多少，主池就等量销毁多少；预留耗尽时不阻断卖出。
    function _applyReserveFloorDistribution(address seller, uint256 sellAmount) internal {
        address distributor = reserveDistributor;
        if (distributor == address(0)) return;

        (uint256 actual, uint256 companyAmount, uint256 dividendAmount) =
            IGDCReserveDistributor(distributor).distribute(sellAmount);
        if (actual == 0) {
            emit ReserveFloorDistribution(seller, sellAmount, 0, 0, 0);
            return;
        }

        // Distributor 已把 85% 转入 Main；同一交易内登记到累计奖池，失败则整笔卖出回滚。
        if (dividendAmount > 0) {
            IGDCMain(depositContract).onReserveDividend(dividendAmount);
        }

        // 外层 Router 的用户 30% 尚未转入主池；先等量销毁并 sync，保持正确的实际输入差。
        _rawTransfer(pair, DEAD, actual);
        IUniswapV2Pair(pair).sync();
        emit ReserveFloorDistribution(seller, sellAmount, actual, companyAmount, dividendAmount);
    }

    function _mainPoolGdcReserve() internal view returns (uint256 reserve) {
        (uint112 r0, uint112 r1,) = IUniswapV2Pair(pair).getReserves();
        reserve = IUniswapV2Pair(pair).token0() == address(this) ? r0 : r1;
        uint256 poolBalance = balanceOf(pair);
        if (poolBalance < reserve) reserve = poolBalance;
    }

    function _swapGdcForEth(uint256 gdcAmount) internal returns (uint256 bnbOut) {
        if (gdcAmount == 0) return 0;
        address[] memory path = new address[](2);
        path[0] = address(this);
        path[1] = WBNB;

        uint256 before = address(this).balance;
        IUniswapV2Router02(ROUTER).swapExactTokensForETHSupportingFeeOnTransferTokens(
            gdcAmount, 0, path, address(this), block.timestamp
        );
        bnbOut = address(this).balance - before;
    }

    function _addLiquidityEth(uint256 ethAmount, uint256 gdcAmount) internal returns (uint256 minted, uint256 ethUsed) {
        if (ethAmount == 0 || gdcAmount == 0) return (0, 0);
        uint256 lpBefore = IUniswapV2Pair(pair).balanceOf(address(this));
        (, uint256 amountETH, ) = IUniswapV2Router02(ROUTER).addLiquidityETH{value: ethAmount}(
            address(this), gdcAmount, 0, 0, address(this), block.timestamp
        );
        minted = IUniswapV2Pair(pair).balanceOf(address(this)) - lpBefore;
        ethUsed = amountETH;
    }

    function _lockLp(uint256 minted, address seller) internal {
        if (minted == 0) return;
        IUniswapV2Pair(pair).transfer(DEAD, minted);
        emit LpLocked(seller, minted);
    }

    function _sendBNB(address to, uint256 amount) internal {
        if (amount == 0 || to == address(0)) return;
        (bool ok, ) = payable(to).call{value: amount, gas: BNB_PAYOUT_GAS}("");
        if (ok) return;

        emit BnbPayoutFallback(to, amount);
        (bool fallbackOk, ) = payable(companyAccount).call{value: amount, gas: BNB_PAYOUT_GAS}("");
        require(fallbackOk, "BNB transfer failed");
    }

    /// @notice 显式销毁：把自己的 GDC 转入黑洞（totalSupply 不变）
    function burn(uint256 amount) external {
        _transfer(msg.sender, DEAD, amount);
    }

    /// @notice 项目方启动加池：把 GDC 与 BNB 配对入池并把 LP 锁进黑洞
    function initializeLiquidity(uint256 gdcAmount) external payable onlyOwner {
        if (gdcAmount == 0 || msg.value == 0) revert InvalidLiquidity();

        _rawTransfer(msg.sender, address(this), gdcAmount);
        _approve(address(this), ROUTER, type(uint256).max);

        uint256 lpBefore = IUniswapV2Pair(pair).balanceOf(address(this));
        IUniswapV2Router02(ROUTER).addLiquidityETH{value: msg.value}(
            address(this), gdcAmount, 0, 0, address(this), block.timestamp
        );
        uint256 minted = IUniswapV2Pair(pair).balanceOf(address(this)) - lpBefore;
        IUniswapV2Pair(pair).transfer(DEAD, minted);

        emit LiquidityInitialized(gdcAmount, msg.value, minted);
    }
}
