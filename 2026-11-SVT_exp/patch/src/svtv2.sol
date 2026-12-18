// SPDX-License-Identifier: MIT
pragma solidity ^0.8.19;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
}

interface ISwapRouter {
    function factory() external pure returns (address);
    function WETH() external pure returns (address);
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn, uint256 amountOutMin, address[] calldata path, address to, uint256 deadline
    ) external;
}

interface ISwapFactory {
    function createPair(address tokenA, address tokenB) external returns (address pair);
}

interface ISwapPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function sync() external;
}

interface IQuotaToken {
    function balanceOf(address account) external view returns (uint256);
    function burnQuota(address user, uint256 amount) external;
}

contract SVTv2 is IERC20 {
    string private constant _name = unicode"星瀚";
    string private constant _symbol = "SVT";
    uint8 private constant _decimals = 18;
    uint256 private constant _totalSupply = 100_000 * 1e18;

    uint256 public constant BURN_TARGET = 90_000 * 1e18;
    uint256 public constant IDLE_PERIOD = 15 days;   // 15 天没有加池子 → 二阶段
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;

    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;

    address public owner;
    address public wallet1;
    address public wallet2;

    ISwapRouter public immutable router;
    address public immutable WBNB;
    address public immutable pair;

    IQuotaToken public quotaToken;

    bool public tradingEnabled;
    bool public phase2;
    uint256 public totalSellBurned;
    uint256 public pendingPoolBurn;
    uint256 public minPoolReserve = 100 * 1e18;
    uint256 public burnCapBP = 300; // 单笔销毁封顶 = 池子的 3%

    // 加池子活跃度(用 LP totalSupply 增加判定"加过池子",只有 mint LP 才会变大)
    uint256 public lastLpSupply;
    uint256 public lastAddLiquidityTime;

    mapping(address => bool) public isFeeExempt;
    mapping(address => bool) public isDividendExempt;

    // ===== 税费记账(SVT) =====
    uint256 public tokensForWallet1;
    uint256 public tokensForWallet2;
    uint256 public tokensForLp;
    uint256 public swapThreshold = 5 * 1e18;
    uint256 public feeCooldown = 30;
    uint256 public lastFeeSwapTime;
    uint256 public feeSlippageBP = 1500;

    // ===== LP 分红(最初版:轮询推送,按实时 LP 余额加权)=====
    address[] public lpHolders;
    mapping(address => bool) public isLpHolder;
    uint256 public currentIndex;
    uint256 public minDistributeBNB = 0.02 ether;
    uint256 public dividendGasLimit = 300_000;

    bool private inSwap;
    bool private inDividend;
    modifier lockSwap() { inSwap = true; _; inSwap = false; }
    modifier onlyOwner() { require(msg.sender == owner, "not owner"); _; }

    event PhaseAdvanced(uint8 phase, string reason);
    event PoolBurn(uint256 amount, uint256 totalBurned);
    event TradingEnabled(uint256 time);

    constructor(address router_, address quotaToken_, address wallet1_, address wallet2_) {
        require(wallet1_ != address(0) && wallet2_ != address(0), "zero addr");
        owner = msg.sender;
        wallet1 = wallet1_;
        wallet2 = wallet2_;
        quotaToken = IQuotaToken(quotaToken_);

        router = ISwapRouter(router_);
        WBNB = router.WETH();
        pair = ISwapFactory(router.factory()).createPair(address(this), WBNB);

        isFeeExempt[msg.sender] = true;
        isFeeExempt[address(this)] = true;
        isFeeExempt[wallet1_] = true;
        isFeeExempt[wallet2_] = true;

        isDividendExempt[pair] = true;
        isDividendExempt[address(this)] = true;
        isDividendExempt[DEAD] = true;
        isDividendExempt[address(0)] = true;

        _allowances[address(this)][router_] = type(uint256).max;
        _balances[msg.sender] = _totalSupply;
        emit Transfer(address(0), msg.sender, _totalSupply);
    }

    receive() external payable {}

    // ===================== ERC20 =====================
    function name() external pure returns (string memory) { return _name; }
    function symbol() external pure returns (string memory) { return _symbol; }
    function decimals() external pure returns (uint8) { return _decimals; }
    function totalSupply() external pure override returns (uint256) { return _totalSupply; }
    function balanceOf(address a) public view override returns (uint256) { return _balances[a]; }
    function allowance(address o, address s) external view override returns (uint256) { return _allowances[o][s]; }
    function approve(address s, uint256 a) external override returns (bool) { _approve(msg.sender, s, a); return true; }
    function transfer(address to, uint256 a) external override returns (bool) { _transfer(msg.sender, to, a); return true; }
    function transferFrom(address f, address to, uint256 a) external override returns (bool) {
        uint256 allowed = _allowances[f][msg.sender];
        if (allowed != type(uint256).max) { require(allowed >= a, "allowance"); _approve(f, msg.sender, allowed - a); }
        _transfer(f, to, a);
        return true;
    }
    function _approve(address o, address s, uint256 a) private {
        require(o != address(0) && s != address(0), "zero");
        _allowances[o][s] = a; emit Approval(o, s, a);
    }

    // ===================== 核心转账 =====================
    function _transfer(address from, address to, uint256 amount) private {
        require(from != address(0) && to != address(0), "zero");
        require(amount > 0, "zero amount");
        require(_balances[from] >= amount, "balance");

        bool exempt = isFeeExempt[from] || isFeeExempt[to];
        address r = address(router);

        // 安全判定:不看 WBNB → 闪电买入照样被判买入
        bool isBuy  = (from == pair) && (to != r) && (to != pair);
        bool isSell = (to == pair) && (from != r) && (from != pair);

        // 反闪电:买入时 WBNB 必须已先付进池子;闪电兑换"先拿币后付钱" → revert
        if (isBuy) require(_wbnbAboveReserve(), "flash buy blocked");

        bool pairInvolved = (from == pair || to == pair);
        if (pairInvolved) {
            if (!tradingEnabled) { require(exempt, "not launched"); }
            else { _syncLpActivity(); _checkIdle(); }
        }

        // 挂账补烧 + 税费兑换 + 分红:仅普通路径(不涉及 pair/路由中转),防重入
        bool cleanPath = (!inSwap && from != pair && to != pair && from != r && to != r);
        if (cleanPath && tradingEnabled) {
            _processPoolBurn();
            if (_balances[address(this)] >= swapThreshold) _swapFeesToBNB();
        }

        uint256 received = amount;
        if (!exempt && (isBuy || isSell)) {
            received = _takeFeeAndBurn(from, to, isBuy, isSell, amount);
        }

        _balances[from] -= received;
        _balances[to] += received;
        emit Transfer(from, to, received);

        // 登记 LP 持有者(向 pair 转账者可能是加池者,强制登记;其余持有 LP 才登记)
        if (to == pair) _addLpHolder(from, true); else _addLpHolder(from, false);
        _addLpHolder(to, false);

        // 派发分红:仅普通路径
        if (cleanPath && address(this).balance >= minDistributeBNB) _processDividends();
    }

    // 税费(3%)+ 第一阶段卖出销毁。抽成独立函数避免 stack too deep。
    function _takeFeeAndBurn(address from, address to, bool isBuy, bool isSell, uint256 amount)
        private returns (uint256 received)
    {
        // 第一阶段买入:扣额度(闪电买入也走这,没额度 → revert)。红线。
        if (isBuy && !phase2 && address(quotaToken) != address(0)) {
            require(quotaToken.balanceOf(to) >= amount, "insufficient quota");
            quotaToken.burnQuota(to, amount);
        }
        // 3% 税:1% 钱包1 + 1% 钱包2 + 1% LP分红。红线。
        uint256 w1 = amount / 100;
        uint256 w2 = amount / 100;
        uint256 lp = amount * 3 / 100 - w1 - w2;
        uint256 fee = w1 + w2 + lp;
        _balances[from] -= fee;
        _balances[address(this)] += fee;
        tokensForWallet1 += w1; tokensForWallet2 += w2; tokensForLp += lp;
        emit Transfer(from, address(this), fee);
        received = amount - fee;

        // FIX: a taxed sell no longer burns SVT out of the pair and sync()s it. Burning the pair's
        // SVT while its WBNB stays put raised the price without anyone paying for it, and the seller
        // skimmed the sold tokens back. The 3% fee above is now the whole cost of a sell: the pair's
        // reserves move only through its own swap, mint and burn. Nothing adds to pendingPoolBurn
        // any more, so _burnFromPool (which burns the pair's balance and syncs) is not reached.
    }

    // 池内 WBNB 是否已先付(反闪电买入校验)
    function _wbnbAboveReserve() private view returns (bool) {
        (uint112 r0, uint112 r1, ) = ISwapPair(pair).getReserves();
        uint256 rWbnb = WBNB < address(this) ? r0 : r1;
        return IERC20(WBNB).balanceOf(pair) > rWbnb;
    }

    // 用 LP totalSupply 的增加判定"加过池子"(只有 mint LP 会让它变大)
    function _syncLpActivity() private {
        uint256 cur = ISwapPair(pair).totalSupply();
        if (cur > lastLpSupply) lastAddLiquidityTime = block.timestamp; // 有人加池 → 重置计时
        lastLpSupply = cur;
    }

    // ===================== 池子销毁(封顶 + sync) =====================
    function _burnFromPool(uint256 want) private returns (uint256 burned) {
        if (want == 0 || totalSellBurned >= BURN_TARGET) return 0; // 销毁不再看 phase2,只看是否烧满9万
        uint256 pairBal = _balances[pair];
        if (pairBal <= minPoolReserve) return 0;

        burned = want;
        uint256 cap = pairBal * burnCapBP / 10000;
        if (burned > cap) burned = cap;
        uint256 maxByReserve = pairBal - minPoolReserve;
        if (burned > maxByReserve) burned = maxByReserve;
        uint256 remaining = BURN_TARGET - totalSellBurned;
        if (burned > remaining) burned = remaining;
        if (burned == 0) return 0;

        _balances[pair] -= burned;
        _balances[address(0)] += burned;   // 销毁进零地址
        totalSellBurned += burned;
        emit Transfer(pair, address(0), burned);
        emit PoolBurn(burned, totalSellBurned);

        ISwapPair(pair).sync();

        if (totalSellBurned >= BURN_TARGET) {
            phase2 = true;
            pendingPoolBurn = 0;
            emit PhaseAdvanced(2, "burn target reached");
        }
    }

    function _processPoolBurn() private {
        if (totalSellBurned >= BURN_TARGET) { if (pendingPoolBurn != 0) pendingPoolBurn = 0; return; }
        uint256 pending = pendingPoolBurn;
        if (pending == 0) return;
        uint256 burned = _burnFromPool(pending);
        pendingPoolBurn = totalSellBurned >= BURN_TARGET ? 0 : pending - burned;
    }

    function processPoolBurn() external { require(!inSwap, "in swap"); _processPoolBurn(); }

    // ===================== 15 天无加池 =====================
    function _checkIdle() private {
        if (!phase2 && tradingEnabled && lastAddLiquidityTime != 0 &&
            block.timestamp >= lastAddLiquidityTime + IDLE_PERIOD) {
            phase2 = true; // 只免额度;不清挂账,销毁继续跑到 9 万(进阶段二)
            emit PhaseAdvanced(2, "15 days no addLiquidity");
        }
    }
    function triggerIdlePhase2() external { _syncLpActivity(); _checkIdle(); }

    // ===================== 手续费兑换 =====================
    function _swapFeesToBNB() private lockSwap {
        uint256 w1 = tokensForWallet1;
        uint256 w2 = tokensForWallet2;
        uint256 lp = tokensForLp;
        uint256 total = w1 + w2 + lp;
        if (total == 0) return;

        uint256 amountIn = _balances[address(this)];
        if (amountIn > total) amountIn = total;
        if (amountIn == 0) return;

        uint256 minOut = _expectedBnbOut(amountIn) * (10000 - feeSlippageBP) / 10000;

        address[] memory path = new address[](2);
        path[0] = address(this); path[1] = WBNB;
        uint256 before = address(this).balance;
        try router.swapExactTokensForETHSupportingFeeOnTransferTokens(amountIn, minOut, path, address(this), block.timestamp) {}
        catch { return; }
        uint256 got = address(this).balance - before;

        tokensForWallet1 = 0; tokensForWallet2 = 0; tokensForLp = 0;
        if (got == 0) return;

        uint256 bnbW1 = got * w1 / total;
        uint256 bnbW2 = got * w2 / total;
        // 剩余(≈1/3)留在合约 = LP 分红池
        if (bnbW1 > 0) { (bool a,) = wallet1.call{value: bnbW1, gas: 50000}(""); a; }
        if (bnbW2 > 0) { (bool b,) = wallet2.call{value: bnbW2, gas: 50000}(""); b; }
    }

    function _expectedBnbOut(uint256 amountIn) private view returns (uint256) {
        (uint112 r0, uint112 r1,) = ISwapPair(pair).getReserves();
        uint256 rSvt = WBNB < address(this) ? r1 : r0;
        uint256 rBnb = WBNB < address(this) ? r0 : r1;
        if (rSvt == 0) return 0;
        uint256 inWithFee = amountIn * 9975;
        return (inWithFee * rBnb) / (rSvt * 10000 + inWithFee);
    }

    function processFees() external {
        require(!inSwap, "in swap");
        require(tradingEnabled, "not launched");
        require(block.timestamp >= lastFeeSwapTime + feeCooldown, "cooldown");
        lastFeeSwapTime = block.timestamp;
        _processPoolBurn();
        _swapFeesToBNB();
    }

    // ===================== LP 分红(链上加权轮询推送) =====================
    function _addLpHolder(address adr, bool force) private {
        if (isLpHolder[adr] || isDividendExempt[adr] || adr == pair) return;
        if (!force && ISwapPair(pair).balanceOf(adr) == 0) return;
        isLpHolder[adr] = true;
        lpHolders.push(adr);
    }

    function registerLpHolder(address adr) external {
        require(ISwapPair(pair).balanceOf(adr) > 0, "no LP");
        _addLpHolder(adr, true);
    }

    function _processDividends() private {
        if (inDividend) return;
        inDividend = true;
        _distributeDividends();
        inDividend = false;
    }

    function _distributeDividends() private {
        uint256 pool = address(this).balance;
        uint256 count = lpHolders.length;
        if (pool == 0 || count == 0) return;

        uint256 totalLP = ISwapPair(pair).totalSupply()
            - ISwapPair(pair).balanceOf(DEAD)
            - ISwapPair(pair).balanceOf(address(0));
        if (totalLP == 0) return;

        uint256 gasLeft = gasleft();
        uint256 gasUsed;
        uint256 iterations;
        while (gasUsed < dividendGasLimit && iterations < count) {
            if (currentIndex >= count) currentIndex = 0;
            address holder = lpHolders[currentIndex];
            uint256 lpBal = ISwapPair(pair).balanceOf(holder);
            if (lpBal > 0 && !isDividendExempt[holder]) {
                uint256 amt = pool * lpBal / totalLP;
                if (amt > 0 && address(this).balance >= amt) {
                    (bool ok, ) = holder.call{value: amt, gas: 30000}("");
                    ok;
                }
            }
            unchecked {
                gasUsed += gasLeft - gasleft();
                gasLeft = gasleft();
                currentIndex++;
                iterations++;
            }
        }
    }

    function processDividends() external { _processDividends(); }
    function lpHolderCount() external view returns (uint256) { return lpHolders.length; }

    // ===================== 管理(仅上线前配置,可 renounce) =====================
    function launch() external onlyOwner {
        require(!tradingEnabled, "launched");
        tradingEnabled = true;
        lastLpSupply = ISwapPair(pair).totalSupply();
        lastAddLiquidityTime = block.timestamp; // 15 天计时从上线开始
        emit TradingEnabled(block.timestamp);
    }
    function setQuotaToken(address t) external onlyOwner { quotaToken = IQuotaToken(t); }
    function setFeeExempt(address a, bool b) external onlyOwner { isFeeExempt[a] = b; }
    function setDividendExempt(address a, bool b) external onlyOwner { isDividendExempt[a] = b; }
    function setWallets(address a, address b) external onlyOwner {
        require(a != address(0) && b != address(0), "zero"); wallet1 = a; wallet2 = b;
    }
    function setBurnCapBP(uint256 bp) external onlyOwner { require(bp <= 1000, "too high"); burnCapBP = bp; }
    function setSwapThreshold(uint256 v) external onlyOwner { swapThreshold = v; }
    function setMinPoolReserve(uint256 v) external onlyOwner { require(v >= 1e18, "low"); minPoolReserve = v; }
    function setMinDistributeBNB(uint256 v) external onlyOwner { minDistributeBNB = v; }
    function setDividendGasLimit(uint256 g) external onlyOwner { require(g <= 2_000_000, "too high"); dividendGasLimit = g; }
    function setFeeParams(uint256 cooldown, uint256 slippageBP) external onlyOwner {
        require(slippageBP <= 3000, "slip"); feeCooldown = cooldown; feeSlippageBP = slippageBP;
    }
    function transferOwnership(address n) external onlyOwner { require(n != address(0), "zero"); owner = n; }
    function renounceOwnership() external onlyOwner { owner = address(0); }
    function rescueToken(address t, uint256 a) external onlyOwner { require(t != address(this), "no SVT"); IERC20(t).transfer(owner, a); }
    /// 取回卡在合约、无法分发的原生 BNB(仅 owner;renounce 前可用)
    function rescueBNB(address to, uint256 amount) external onlyOwner {
        require(to != address(0), "zero");
        (bool ok, ) = to.call{value: amount}("");
        require(ok, "fail");
    }

    // ===================== 查询 =====================
    /// 1=需额度+销毁  2=免额度+仍销毁(15天先触发)  3=免额度+不销毁(烧满9万)
    function currentPhase() external view returns (uint8) {
        if (totalSellBurned >= BURN_TARGET) return 3;
        if (phase2 || (tradingEnabled && lastAddLiquidityTime != 0 && block.timestamp >= lastAddLiquidityTime + IDLE_PERIOD)) return 2;
        return 1;
    }
    function burnCompleted() external view returns (bool) { return totalSellBurned >= BURN_TARGET; }
    function quotaFree() external view returns (bool) { return phase2; }
    function remainingBurn() external view returns (uint256) {
        return totalSellBurned >= BURN_TARGET ? 0 : BURN_TARGET - totalSellBurned;
    }
    function secondsUntilIdlePhase2() external view returns (uint256) {
        if (phase2 || lastAddLiquidityTime == 0) return 0;
        uint256 deadline = lastAddLiquidityTime + IDLE_PERIOD;
        return block.timestamp >= deadline ? 0 : deadline - block.timestamp;
    }
}
