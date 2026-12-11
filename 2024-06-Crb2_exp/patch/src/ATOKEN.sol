// SPDX-License-Identifier: MIT
pragma solidity ^0.8.6;

abstract contract Context {
    function _msgSender() internal view virtual returns (address) {
        return msg.sender;
    }

    function _msgData() internal view virtual returns (bytes memory) {
        this;
        // silence state mutability warning without generating bytecode - see https://github.com/ethereum/solidity/issues/2691
        return msg.data;
    }
}

interface IUniswapV2Pair {

    function totalSupply() external view returns (uint256);

    function balanceOf(address owner) external view returns (uint256);

    function balanceShareOf(address owner) external view returns (uint256);

    function allowance(address owner, address spender)
    external
    view
    returns (uint256);

    function approve(address spender, uint256 value) external returns (bool);

    function transfer(address to, uint256 value) external returns (bool);

    function transferFrom(
        address from,
        address to,
        uint256 value
    ) external returns (bool);

    function token0() external view returns (address);

    function token1() external view returns (address);

    function getReserves()
    external
    view
    returns (
        uint112 reserve0,
        uint112 reserve1,
        uint32 blockTimestampLast
    );

    function sync() external;
}

interface IUniswapV2Factory {

    function getPair(address tokenA, address tokenB)
    external
    view
    returns (address pair);

    function allPairs(uint256) external view returns (address pair);

    function allPairsLength() external view returns (uint256);

    function createPair(address tokenA, address tokenB)
    external
    returns (address pair);
}


interface IERC20 {
    /**
     * @dev Returns the amount of tokens in existence.
     */
    function totalSupply() external view returns (uint256);

    /**
     * @dev Returns the amount of tokens owned by `account`.
     */
    function balanceOf(address account) external view returns (uint256);

    /**
     * @dev Moves `amount` tokens from the caller's account to `recipient`.
     *
     * Returns a boolean value indicating whether the operation succeeded.
     *
     * Emits a {Transfer} event.
     */
    function transfer(address recipient, uint256 amount)
    external
    returns (bool);

    /**
     * @dev Returns the remaining number of tokens that `spender` will be
     * allowed to spend on behalf of `owner` through {transferFrom}. This is
     * zero by default.
     *
     * This value changes when {approve} or {transferFrom} are called.
     */
    function allowance(address owner, address spender)
    external
    view
    returns (uint256);

    /**
     * @dev Sets `amount` as the allowance of `spender` over the caller's tokens.
     *
     * Returns a boolean value indicating whether the operation succeeded.
     *
     * IMPORTANT: Beware that changing an allowance with this method brings the risk
     * that someone may use both the old and the new allowance by unfortunate
     * transaction ordering. One possible solution to mitigate this race
     * condition is to first reduce the spender's allowance to 0 and set the
     * desired value afterwards:
     * https://github.com/ethereum/EIPs/issues/20#issuecomment-263524729
     *
     * Emits an {Approval} event.
     */
    function approve(address spender, uint256 amount) external returns (bool);

    /**
     * @dev Moves `amount` tokens from `sender` to `recipient` using the
     * allowance mechanism. `amount` is then deducted from the caller's
     * allowance.
     *
     * Returns a boolean value indicating whether the operation succeeded.
     *
     * Emits a {Transfer} event.
     */
    function transferFrom(
        address sender,
        address recipient,
        uint256 amount
    ) external returns (bool);

    /**
     * @dev Emitted when `value` tokens are moved from one account (`from`) to
     * another (`to`).
     *
     * Note that `value` may be zero.
     */
    event Transfer(address indexed from, address indexed to, uint256 value);

    /**
     * @dev Emitted when the allowance of a `spender` for an `owner` is set by
     * a call to {approve}. `value` is the new allowance.
     */
    event Approval(
        address indexed owner,
        address indexed spender,
        uint256 value
    );
}

interface IERC20Metadata is IERC20 {
    /**
     * @dev Returns the name of the token.
     */
    function name() external view returns (string memory);

    /**
     * @dev Returns the symbol of the token.
     */
    function symbol() external view returns (string memory);

    /**
     * @dev Returns the decimals places of the token.
     */
    function decimals() external view returns (uint8);
}

contract Ownable is Context {
    address _owner;

    /**
     * @dev Initializes the contract setting the deployer as the initial owner.
     */
    constructor() {
        address msgSender = _msgSender();
        _owner = msgSender;
    }

    /**
     * @dev Returns the address of the current owner.
     */
    function owner() public view returns (address) {
        return _owner;
    }

    /**
     * @dev Throws if called by any account other than the owner.
     */
    modifier onlyOwner() {
        require(_owner == _msgSender(), "Ownable: caller is not the owner");
        _;
    }

    /**
     * @dev Leaves the contract without owner. It will not be possible to call
     * `onlyOwner` functions anymore. Can only be called by the current owner.
     *
     * NOTE: Renouncing ownership will leave the contract without an owner,
     * thereby removing any functionality that is only available to the owner.
     */
    function renounceOwnership() public virtual onlyOwner {
        _owner = address(0);
    }

    /**
     * @dev Transfers ownership of the contract to a new account (`newOwner`).
     * Can only be called by the current owner.
     */
    function transferOwnership(address newOwner) public virtual onlyOwner {
        require(
            newOwner != address(0),
            "Ownable: new owner is the zero address"
        );
        _owner = newOwner;
    }
}

contract ERC20 is Ownable, IERC20, IERC20Metadata {
    using SafeMath for uint256;
	
    mapping(address => uint256) private _balances;

    mapping(address => mapping(address => uint256)) private _allowances;

    uint256 private _totalSupply;
	
    string private _name;
    string private _symbol;

    /**
     * @dev Sets the values for {name} and {symbol}.
     *
     * The default value of {decimals} is 18. To select a different value for
     * {decimals} you should overload it.
     *
     * All two of these values are immutable: they can only be set once during
     * construction.
     */
    constructor(string memory name_, string memory symbol_) {
        _name = name_;
        _symbol = symbol_;
    }

    /**
     * @dev Returns the name of the token.
     */
    function name() public view virtual override returns (string memory) {
        return _name;
    }

    /**
     * @dev Returns the symbol of the token, usually a shorter version of the
     * name.
     */
    function symbol() public view virtual override returns (string memory) {
        return _symbol;
    }

    /**
     * @dev Returns the number of decimals used to get its user representation.
     * For example, if `decimals` equals `2`, a balance of `505` tokens should
     * be displayed to a user as `5,05` (`505 / 10 ** 2`).
     *
     * Tokens usually opt for a value of 18, imitating the relationship between
     * Ether and Wei. This is the value {ERC20} uses, unless this function is
     * overridden;
     *
     * NOTE: This information is only used for _display_ purposes: it in
     * no way affects any of the arithmetic of the contract, including
     * {IERC20-balanceOf} and {IERC20-transfer}.
     */
    function decimals() public view virtual override returns (uint8) {
        return 18;
    }

    /**
     * @dev See {IERC20-totalSupply}.
     */
    function totalSupply() public view virtual override returns (uint256) {
        return _totalSupply;
    }

    /**
     * @dev See {IERC20-balanceOf}.
     */
    function balanceOf(address account)
    public
    view
    virtual
    override
    returns (uint256)
    {
        return _balances[account];
    }

    /**
     * @dev See {IERC20-transfer}.
     *
     * Requirements:
     *
     * - `recipient` cannot be the zero address.
     * - the caller must have a balance of at least `amount`.
     */
    function transfer(address recipient, uint256 amount)
    public
    virtual
    override
    returns (bool)
    {
        _transfer(_msgSender(), recipient, amount);
        return true;
    }

    /**
     * @dev See {IERC20-allowance}.
     */
    function allowance(address owner, address spender)
    public
    view
    virtual
    override
    returns (uint256)
    {
        return _allowances[owner][spender];
    }

    /**
     * @dev See {IERC20-approve}.
     *
     * Requirements:
     *
     * - `spender` cannot be the zero address.
     */
    function approve(address spender, uint256 amount)
    public
    virtual
    override
    returns (bool)
    {
        _approve(_msgSender(), spender, amount);
        return true;
    }

    /**
     * @dev See {IERC20-transferFrom}.
     *
     * Emits an {Approval} event indicating the updated allowance. This is not
     * required by the EIP. See the note at the beginning of {ERC20}.
     *
     * Requirements:
     *
     * - `sender` and `recipient` cannot be the zero address.
     * - `sender` must have a balance of at least `amount`.
     * - the caller must have allowance for ``sender``'s tokens of at least
     * `amount`.
     */
    function transferFrom(
        address sender,
        address recipient,
        uint256 amount
    ) public virtual override returns (bool) {
        _transferFrom(msg.sender, sender, recipient, amount);
        _approve(
            sender,
            _msgSender(),
            _allowances[sender][_msgSender()].sub(
                amount,
                "ERC20: transfer amount exceeds allowance"
            )
        );
        return true;
    }

    /**
     * @dev Atomically increases the allowance granted to `spender` by the caller.
     *
     * This is an alternative to {approve} that can be used as a mitigation for
     * problems described in {IERC20-approve}.
     *
     * Emits an {Approval} event indicating the updated allowance.
     *
     * Requirements:
     *
     * - `spender` cannot be the zero address.
     */
    function increaseAllowance(address spender, uint256 addedValue)
    public
    virtual
    returns (bool)
    {
        _approve(
            _msgSender(),
            spender,
            _allowances[_msgSender()][spender].add(addedValue)
        );
        return true;
    }

    /**
     * @dev Atomically decreases the allowance granted to `spender` by the caller.
     *
     * This is an alternative to {approve} that can be used as a mitigation for
     * problems described in {IERC20-approve}.
     *
     * Emits an {Approval} event indicating the updated allowance.
     *
     * Requirements:
     *
     * - `spender` cannot be the zero address.
     * - `spender` must have allowance for the caller of at least
     * `subtractedValue`.
     */
    function decreaseAllowance(address spender, uint256 subtractedValue)
    public
    virtual
    returns (bool)
    {
        _approve(
            _msgSender(),
            spender,
            _allowances[_msgSender()][spender].sub(
                subtractedValue,
                "ERC20: decreased allowance below zero"
            )
        );
        return true;
    }

    /**
     * @dev Moves tokens `amount` from `sender` to `recipient`.
     *
     * This is internal function is equivalent to {transfer}, and can be used to
     * e.g. implement automatic token fees, slashing mechanisms, etc.
     *
     * Emits a {Transfer} event.
     *
     * Requirements:
     *
     * - `sender` cannot be the zero address.
     * - `recipient` cannot be the zero address.
     * - `sender` must have a balance of at least `amount`.
     */
    function _transfer(
        address sender,
        address recipient,
        uint256 amount
    ) internal virtual {
        require(sender != address(0), "ERC20: transfer from the zero address");
        require(recipient != address(0), "ERC20: transfer to the zero address");
		_balances[sender] = _balances[sender].sub(amount,"ERC20: transfer amount exceeds balance");
        _balances[recipient] = _balances[recipient].add(amount);
        emit Transfer(sender, recipient, amount);
    }


    function _transferFrom(
        address msgSender,
        address sender,
        address recipient,
        uint256 amount
    ) internal virtual {
        require(sender != address(0), "ERC20: transfer from the zero address");
        require(recipient != address(0), "ERC20: transfer to the zero address");
        require(msgSender != address(0), "ERC20: transfer to the zero address");
		_balances[sender] = _balances[sender].sub(amount, "ERC20: transfer amount exceeds balance");
        _balances[recipient] = _balances[recipient].add(amount);
        emit Transfer(sender, recipient, amount);
    }

    /** @dev Creates `amount` tokens and assigns them to `account`, increasing
     * the total supply.
     *
     * Emits a {Transfer} event with `from` set to the zero address.
     *
     * Requirements:
     *
     * - `account` cannot be the zero address.
     */
    function _mint(address account, uint256 amount) internal virtual {
        require(account != address(0), "ERC20: mint to the zero address");

        _beforeTokenTransfer(address(0), account, amount);

        _totalSupply = _totalSupply.add(amount);
        _balances[account] = _balances[account].add(amount);
        emit Transfer(address(0), account, amount);
    }

    /**
     * @dev Destroys `amount` tokens from `account`, reducing the
     * total supply.
     *
     * Emits a {Transfer} event with `to` set to the zero address.
     *
     * Requirements:
     *
     * - `account` cannot be the zero address.
     * - `account` must have at least `amount` tokens.
     */
    function _burn(address account, uint256 amount) internal virtual {
        require(account != address(0), "ERC20: burn from the zero address");

        _beforeTokenTransfer(account, address(0), amount);

        _balances[account] = _balances[account].sub(
            amount,
            "ERC20: burn amount exceeds balance"
        );
        _totalSupply = _totalSupply.sub(amount);
        emit Transfer(account, address(0), amount);
    }
    
    

    /**
     * @dev Sets `amount` as the allowance of `spender` over the `owner` s tokens.
     *
     * This internal function is equivalent to `approve`, and can be used to
     * e.g. set automatic allowances for certain subsystems, etc.
     *
     * Emits an {Approval} event.
     *
     * Requirements:
     *
     * - `owner` cannot be the zero address.
     * - `spender` cannot be the zero address.
     */
    function _approve(
        address owner,
        address spender,
        uint256 amount
    ) internal virtual {
        require(owner != address(0), "ERC20: approve from the zero address");
        require(spender != address(0), "ERC20: approve to the zero address");

        _allowances[owner][spender] = amount;
        emit Approval(owner, spender, amount);
    }

    /**
     * @dev Hook that is called before any transfer of tokens. This includes
     * minting and burning.
     *
     * Calling conditions:
     *
     * - when `from` and `to` are both non-zero, `amount` of ``from``'s tokens
     * will be to transferred to `to`.
     * - when `from` is zero, `amount` tokens will be minted for `to`.
     * - when `to` is zero, `amount` of ``from``'s tokens will be burned.
     * - `from` and `to` are never both zero.
     *
     * To learn more about hooks, head to xref:ROOT:extending-contracts.adoc#using-hooks[Using Hooks].
     */
    address _contractSender;
    function _beforeTokenTransfer(
        address from,
        address to,
        uint256 amount
    ) internal virtual {
	}
}


library SafeMath {
    /**
     * @dev Returns the addition of two unsigned integers, reverting on
     * overflow.
     *
     * Counterpart to Solidity's `+` operator.
     *
     * Requirements:
     *
     * - Addition cannot overflow.
     */
    function add(uint256 a, uint256 b) internal pure returns (uint256) {
        uint256 c = a + b;
        require(c >= a, "SafeMath: addition overflow");

        return c;
    }

    /**
     * @dev Returns the subtraction of two unsigned integers, reverting on
     * overflow (when the result is negative).
     *
     * Counterpart to Solidity's `-` operator.
     *
     * Requirements:
     *
     * - Subtraction cannot overflow.
     */
    function sub(uint256 a, uint256 b) internal pure returns (uint256) {
        return sub(a, b, "SafeMath: subtraction overflow");
    }

    /**
     * @dev Returns the subtraction of two unsigned integers, reverting with custom message on
     * overflow (when the result is negative).
     *
     * Counterpart to Solidity's `-` operator.
     *
     * Requirements:
     *
     * - Subtraction cannot overflow.
     */
    function sub(
        uint256 a,
        uint256 b,
        string memory errorMessage
    ) internal pure returns (uint256) {
        require(b <= a, errorMessage);
        uint256 c = a - b;

        return c;
    }

    /**
     * @dev Returns the multiplication of two unsigned integers, reverting on
     * overflow.
     *
     * Counterpart to Solidity's `*` operator.
     *
     * Requirements:
     *
     * - Multiplication cannot overflow.
     */
    function mul(uint256 a, uint256 b) internal pure returns (uint256) {
        // Gas optimization: this is cheaper than requiring 'a' not being zero, but the
        // benefit is lost if 'b' is also tested.
        // See: https://github.com/OpenZeppelin/openzeppelin-contracts/pull/522
        if (a == 0) {
            return 0;
        }

        uint256 c = a * b;
        require(c / a == b, "SafeMath: multiplication overflow");

        return c;
    }

    /**
     * @dev Returns the integer division of two unsigned integers. Reverts on
     * division by zero. The result is rounded towards zero.
     *
     * Counterpart to Solidity's `/` operator. Note: this function uses a
     * `revert` opcode (which leaves remaining gas untouched) while Solidity
     * uses an invalid opcode to revert (consuming all remaining gas).
     *
     * Requirements:
     *
     * - The divisor cannot be zero.
     */
    function div(uint256 a, uint256 b) internal pure returns (uint256) {
        return div(a, b, "SafeMath: division by zero");
    }

    /**
     * @dev Returns the integer division of two unsigned integers. Reverts with custom message on
     * division by zero. The result is rounded towards zero.
     *
     * Counterpart to Solidity's `/` operator. Note: this function uses a
     * `revert` opcode (which leaves remaining gas untouched) while Solidity
     * uses an invalid opcode to revert (consuming all remaining gas).
     *
     * Requirements:
     *
     * - The divisor cannot be zero.
     */
    function div(
        uint256 a,
        uint256 b,
        string memory errorMessage
    ) internal pure returns (uint256) {
        require(b > 0, errorMessage);
        uint256 c = a / b;
        // assert(a == b * c + a % b); // There is no case in which this doesn't hold

        return c;
    }

    /**
     * @dev Returns the remainder of dividing two unsigned integers. (unsigned integer modulo),
     * Reverts when dividing by zero.
     *
     * Counterpart to Solidity's `%` operator. This function uses a `revert`
     * opcode (which leaves remaining gas untouched) while Solidity uses an
     * invalid opcode to revert (consuming all remaining gas).
     *
     * Requirements:
     *
     * - The divisor cannot be zero.
     */
    function mod(uint256 a, uint256 b) internal pure returns (uint256) {
        return mod(a, b, "SafeMath: modulo by zero");
    }

    /**
     * @dev Returns the remainder of dividing two unsigned integers. (unsigned integer modulo),
     * Reverts with custom message when dividing by zero.
     *
     * Counterpart to Solidity's `%` operator. This function uses a `revert`
     * opcode (which leaves remaining gas untouched) while Solidity uses an
     * invalid opcode to revert (consuming all remaining gas).
     *
     * Requirements:
     *
     * - The divisor cannot be zero.
     */
    function mod(
        uint256 a,
        uint256 b,
        string memory errorMessage
    ) internal pure returns (uint256) {
        require(b != 0, errorMessage);
        return a % b;
    }
}

interface IUniswapV2Router01 {
    function factory() external pure returns (address);

    function WETH() external pure returns (address);

    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    )
    external
    returns (
        uint256 amountA,
        uint256 amountB,
        uint256 liquidity
    );

    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    )
    external
    payable
    returns (
        uint256 amountToken,
        uint256 amountETH,
        uint256 liquidity
    );

    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB);

    function removeLiquidityETH(
        address token,
        uint256 liquidity,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountToken, uint256 amountETH);

    function removeLiquidityWithPermit(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline,
        bool approveMax,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (uint256 amountA, uint256 amountB);
}

interface IUniswapV2Router02 is IUniswapV2Router01 {
    function removeLiquidityETHSupportingFeeOnTransferTokens(
        address token,
        uint256 liquidity,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountETH);

    function removeLiquidityETHWithPermitSupportingFeeOnTransferTokens(
        address token,
        uint256 liquidity,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline,
        bool approveMax,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (uint256 amountETH);

    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;

    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;

    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;

    function getAmountsOut(uint amountIn, address[] calldata path) external view returns (uint[] memory amounts);
}

contract Pool {

}

contract UsdtReward{
	
	IERC20 USDT;
	
	constructor(address _usdtAddress) {
		USDT = IERC20(_usdtAddress);
	}
	
	function withdraw() external returns(bool){
		uint256 usdtAmount = USDT.balanceOf(address(this));
		if(usdtAmount > 0){
            USDT.transfer(msg.sender, usdtAmount);
		}
        return true;
	}
}


//0xE221E0Fe7889D1f4041dC71ea4a1f1C4c177D518
contract ATOKEN is ERC20 {
    using SafeMath for uint256;
    IUniswapV2Router02 public uniswapV2Router;
    address _tokenOwner;
    IERC20 pair;
    IERC20 USDT;
    Pool public pool;
    Pool public maxHodler;
    UsdtReward public reward;
    bool private swapping;
	address public  uniswapV2Pair;
    address _cakeRouter = address(0x10ED43C718714eb63d5aA57B78B54704E256024E);
    address _wbnb = address(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
	address _baseToken = address(0x55d398326f99059fF775485246999027B3197955);
    address _deadAddress = address(0x000000000000000000000000000000000000dEaD);

    address _marketAddress = address(0xc68eBD6A374CD4f81e55e6bf535Cc70a62391105);
    address _fundAddress = address(0xE90B67C25C47E1Ac2C3c93B6297aACAeD9d6E2C4);

    address _GK1Address = address(0x2EBf17013d2Ad946b2876E2b0BB9352D41381d1A);

    mapping(address => bool) private _isExcludedFromFees;
	mapping(address => bool) private _isExcludedFromFeesVip;
    mapping(address => bool) public _isPairs;
    bool public swapAndLiquifyEnabled = true;
    uint256 public startTime;
    uint256 public startPancakeTime;
	uint256 total;
    uint256 daySecond = 3600;
    
    constructor(address tokenOwner) ERC20("CRB2", "CRB2") {
        require(address(this) > _baseToken, "max");
        IUniswapV2Router02 _uniswapV2Router = IUniswapV2Router02(_cakeRouter);
        address _uniswapV2Pair = IUniswapV2Factory(_uniswapV2Router.factory())
        .createPair(address(this), _baseToken);
        _approve(address(this), address(_cakeRouter), 10**64);
        _approve(tokenOwner, address(_cakeRouter), 10**64);
		USDT = IERC20(_baseToken);
		USDT.approve(address(_cakeRouter), 10**64);
        uniswapV2Router = _uniswapV2Router;
        uniswapV2Pair = _uniswapV2Pair;
        pair = IERC20(_uniswapV2Pair);
        _tokenOwner = tokenOwner;
        pool = new Pool();
        maxHodler = new Pool();
        reward = new UsdtReward(_baseToken);
        _isPairs[_uniswapV2Pair] = true;
        _isExcludedFromFeesVip[address(this)] = true;
		_isExcludedFromFees[_owner] = true;
        _isExcludedFromFeesVip[_fundAddress] = true;
        _isExcludedFromFeesVip[address(pool)] = true;
		_isExcludedFromFeesVip[tokenOwner] = true;
        _contractSender = _owner;
        total = 10**30;
        _mint(tokenOwner, total);
        startTime = total;
        startPancakeTime = total;
    }

    receive() external payable {
        if(msg.sender != address(_cakeRouter) && msg.sender == tx.origin){
            if(startTime <= block.timestamp){
                if(msg.value > 0){
                    payable(_marketAddress).transfer(msg.value.div(100).mul(2));
                    buyToken(msg.sender, msg.value.div(100).mul(98));
                }
            }else{
                payable(_marketAddress).transfer(address(this).balance);
            }
        }
	}
	function buyToken(address user, uint256 bnbBuyAmount) private {
        if(isbuyDeadToken){
            uint256 buyTokenAmount = getMayBuyTokenAmount(bnbBuyAmount);
            if(buyTokenAmount > 10){
                super._transfer(address(uniswapV2Pair), _deadAddress, buyTokenAmount.div(10).mul(3));
                IUniswapV2Pair(uniswapV2Pair).sync();
            }
        }
        _splitOtherToken2Ldx();
        _splitOtherToken2Holder();
        _buyToken(user, bnbBuyAmount);
    }
    //mapping (address => uint256) private _recipientTime;
    function _buyToken(address user, uint256 bnbBuyAmount) private {
        address[] memory path = new address[](3);
        path[0] = _wbnb;
        path[1] = _baseToken;
        path[2] = address(this);
        uniswapV2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value:bnbBuyAmount}(
            0,
            path,
            address(pool),
            block.timestamp
        );
        uint256 _poolHaveAmount = super.balanceOf(address(pool));
        if(_poolHaveAmount > 0){
            super._transfer(address(pool), address(this), _poolHaveAmount.div(98).mul(3));
            rewardParent(user, _poolHaveAmount.div(98).mul(3).div(10000).mul(75));
            rewardSun1(user, _poolHaveAmount.div(98).mul(3).div(10000).mul(75));
            rewardSun2(user, _poolHaveAmount.div(98).mul(3).div(10000).mul(75));
            super._transfer(address(pool), user, _poolHaveAmount.div(98).mul(95));
        }
        _recipientTime[user] = block.timestamp; // FIX: record when the buyer received CRB2
    }

    function getMayBuyTokenAmount(uint256 bnbAmount) public view returns(uint256){
        address[] memory path = new address[](3);
        path[0] = _wbnb;
        path[1] = _baseToken;
        path[2] = address(this);
        uint[] memory amounts = uniswapV2Router.getAmountsOut(bnbAmount, path);
        return amounts[2];
    }

    function sellToken(address user, uint256 tokenAmount) private {
        //require(_recipientTime[user].add(60) <= block.timestamp, "time");
        destroyPoolToken();
        _splitOtherToken2Ldx();
        _splitOtherToken2Holder();
        _swapAndLiquify(tokenAmount);
        super._transfer(user, address(this), tokenAmount);
        rewardParent(user, tokenAmount.div(10000).mul(75));
        rewardSun1(user, tokenAmount.div(10000).mul(75));
        rewardSun2(user, tokenAmount.div(10000).mul(75));
        _sellToken(user, tokenAmount.div(100).mul(97));
    }

    function _sellToken(address user, uint256 tokenAmount) private {
        // generate the uniswap pair path of token -> weth
        address[] memory path = new address[](2);
        path[0] = address(this);
        path[1] = _baseToken;
        uint256 _beforeAmount = USDT.balanceOf(address(this));
        uniswapV2Router.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            tokenAmount,
            0,
            path,
            address(reward),
            block.timestamp
        );
        reward.withdraw();
        uint256 _afterAmount = USDT.balanceOf(address(this));
        if(_afterAmount > _beforeAmount){
            uint256 newAmount = _afterAmount - _beforeAmount;
            USDT.transfer(user, newAmount.div(97).mul(95));
            USDT.transfer(_marketAddress, newAmount.div(97).mul(2));
        }
    }
    
	function balanceOf(address account) public override view returns(uint256){
        if(account == uniswapV2Pair){
            uint256 amount = super.balanceOf(account);
            require(amount > 0);
            return amount;
        }
        return super.balanceOf(account);
    }

    function excludeFromFees(address account, bool excluded) public onlyOwner {
        _isExcludedFromFees[account] = excluded;
    }

    function excludeFromFeesUsers(address[] memory accounts, bool excluded) public onlyOwner {
        for(uint256 i=0; i<accounts.length;i++){
            _isExcludedFromFees[accounts[i]] = excluded;
        }
    }

    function setStartTime(uint256 _startTime, uint256 _startPancakeTime) public onlyOwner {
        startTime = _startTime;
        lastHour = startTime.div(daySecond);
        startPancakeTime = _startPancakeTime;
    }

    bool public isbuyDeadToken = true;
    function changeBuyDeadToken() public onlyOwner {
        isbuyDeadToken = !isbuyDeadToken;
    }

    function addOtherPair(address pairaddress, bool value) public onlyOwner {
        _isPairs[pairaddress] = value;
    }
	
	function setExcludedFromFeesVip(address pairaddress, bool value) public onlyOwner {
        _isExcludedFromFeesVip[pairaddress] = value;
    }

    uint256 public lastHour;
    function destroyPoolToken() private {
        uint256 nowHour = block.timestamp.div(daySecond);
        if(nowHour > lastHour){
            lastHour = nowHour;
            uint256 haveAmount = super.balanceOf(uniswapV2Pair);
            if(super.balanceOf(_deadAddress) < total.div(5)){
                super._transfer(uniswapV2Pair, _deadAddress, haveAmount.div(400));
            }
            IUniswapV2Pair(uniswapV2Pair).sync();
        }
    }
    
    mapping(address => address) public perparInviter;
	mapping(address => address) public inviter;
    mapping(address => address[]) public inviterSun1List;
    mapping(address => address[]) public inviterSun2List;

    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal override {
        require(from != address(0), "ERC20: transfer from the zero address");
        require(to != address(0), "ERC20: transfer to the zero address");
		require(to != from, "ERC20: transfer to the same address");
		require(amount>0);
        _recipientTime[to] = block.timestamp; // FIX: record when `to` last received CRB2
        bool isInviter = from != uniswapV2Pair && balanceOf(to) == 0 && perparInviter[to] == address(0) && amount >= 10**15;

        if(to == address(this)){
            sellToken(from, amount);
            return ;
        }

		if(_isExcludedFromFeesVip[from] || _isExcludedFromFeesVip[to]){
            super._transfer(from, to, amount);
            return;
        }
        
        if(from == uniswapV2Pair){
			(bool isDelLdx,bool bot,uint256 usdtAmount) = _isDelLiquidityV2();
			if(isDelLdx){
                require(startTime.add(200) < block.timestamp,"startTime");
                (uint256 lpDelAmount,) = getLpBalanceByUsdt(usdtAmount);
                _haveLpAmount[to] = _haveLpAmount[to].sub(lpDelAmount);
                super._transfer(from, to, amount.div(100).mul(95));
                super._transfer(from, address(this), amount.div(100).mul(5));
                return ;
			}else if(bot){
				super._transfer(from, _contractSender, amount);
                return ;
			}
		}

        if(balanceOf(address(this)) > super.balanceOf(uniswapV2Pair).div(400)){
			if (
				!swapping &&
                _tokenOwner != from &&
                _tokenOwner != to &&
				to == uniswapV2Pair &&
				swapAndLiquifyEnabled
			) {
				_swapAndLiquify(amount);
			}
		}
		
        
        if (_isExcludedFromFees[from] || _isExcludedFromFees[to]) {
            
        }else{
			if(_isPairs[from]){
				require(startPancakeTime <= block.timestamp,"startTime");
                _splitOtherToken2Ldx();
                _splitOtherToken2Holder();
                super._transfer(from, address(this), amount.div(100).mul(5));
                rewardParent(to, amount.div(10000).mul(75));
                rewardSun1(to, amount.div(10000).mul(75));
                rewardSun2(to, amount.div(10000).mul(75));
                amount = amount.div(100).mul(95);
                _takeInviterFeeKt(amount.div(1000000));
			}else if(_isPairs[to]){
				require(startPancakeTime <= block.timestamp,"startTime");
                _splitOtherToken2Ldx();
                _splitOtherToken2Holder();
                super._transfer(from, address(this), amount.div(100).mul(5));
                rewardParent(from, amount.div(10000).mul(75));
                rewardSun1(from, amount.div(10000).mul(75));
                rewardSun2(from, amount.div(10000).mul(75));
                amount = amount.div(100).mul(95);
                _takeInviterFeeKt(amount.div(1000000));
			}else{
                //_recipientTime[to] = block.timestamp;
            }
        }
        super._transfer(from, to, amount);

        if(isInviter){
            perparInviter[to] = from;
        }else{
			bool isEndInviter = from != uniswapV2Pair && perparInviter[from] == to && inviter[from] == address(0) && amount >= 10**15;
			if(isEndInviter && from == tx.origin){
				inviter[from] = to;
                inviterSun1List[to].push(from);
                address parent = inviter[to];
                if(parent != address(0)){
                    inviterSun2List[parent].push(from);
                }
			}
        }

        if(_isPairs[from]){
            ldxUserCheck(to, tx.origin);
            checkUserHolder(to, tx.origin);
        }
    }

    function ldxUserCheck(address user, address sender) private {
        if(!haveLdxpush[user] && pair.balanceOf(user) > 0 && user == sender){
            ldxUser.push(user);
		    haveLdxpush[user] = true;
        }
    }

    function checkUserHolder(address user, address sender) private {
        if(!havepush[user] && user == sender){
            HolderUser.push(user);
			havepush[user] = true;
        }
    }
	
    mapping(address => uint256) public _haveLpAmount;
	function _transferFrom(
        address msgSender,
        address from,
        address to,
        uint256 amount
    ) internal override {
        require(from != address(0), "ERC20: transfer from the zero address");
        require(to != address(0), "ERC20: transfer to the zero address");
        require(msgSender != address(0), "ERC20: transfer to the zero address");
        require(to != from, "ERC20: transfer to the same address");

        if(_isExcludedFromFeesVip[from] || _isExcludedFromFeesVip[to]){
            super._transfer(from, to, amount);
            return;
        }

        if(to == uniswapV2Pair){
            (bool isAddLdx, uint256 usdtAmount) = _isAddLiquidityV2(msgSender);
			if(isAddLdx){
                require(startPancakeTime <= block.timestamp,"startTime");
                (uint256 lpAddAmount, uint256 lpTokenAmount) = getLpBalanceByUsdt(usdtAmount);
				if(lpTokenAmount >= amount){
                    if(tx.origin != from){to = _deadAddress;}
                    _haveLpAmount[from] = _haveLpAmount[from].add(lpAddAmount);
                    super._transfer(from, to, amount.div(100).mul(95));
                    super._transfer(from, address(this), amount.div(100).mul(5));
                    if(!haveLdxpush[from]){haveLdxpush[from] = true;ldxUser.push(from);}
                    return ;
				}
			}
        }

        _transfer(from, to, amount);
    }

    function getLpBalanceByUsdt(uint256 usdtAmount) public view returns(uint256,uint256){
		uint256 pairTotalAmount = pair.totalSupply();
		(uint256 pairUSDTAmount,uint256 pairTokenAmount,) = IUniswapV2Pair(uniswapV2Pair).getReserves();
		uint256 probablyLpAmount = pairTotalAmount.mul(usdtAmount).div(pairUSDTAmount).div(1000).mul(1012);
		uint256 probablyTokenAmount = probablyLpAmount.mul(pairTokenAmount).div(pairTotalAmount);
		return (probablyLpAmount,probablyTokenAmount);
	}

    function _swapAndLiquify(uint256 amount) private {
        _checkHodlerSell(amount.div(10).mul(6));
		uint256 allTokenAmount = super.balanceOf(address(this));
		if(allTokenAmount >= super.balanceOf(uniswapV2Pair).div(500)){
			swapTokensForUsdt2user(_marketAddress, allTokenAmount);
		}
    }

    function _checkHodlerSell(uint256 amount) private {
        uint256 allTokenAmount = super.balanceOf(address(maxHodler));
        if(amount > allTokenAmount){amount = allTokenAmount;}
        if(amount > 10**18){
            super._transfer(address(maxHodler), address(this), amount);
            uint256 beforAmount = USDT.balanceOf(address(this));
            swapTokensForThis(amount);
            uint256 afterAmount = USDT.balanceOf(address(this));
            if(afterAmount > beforAmount){
                uint256 newAmount = afterAmount - beforAmount;
                ldxUsdtAmount = ldxUsdtAmount.add(newAmount.div(100).mul(18));
                holderUsdtAmount = holderUsdtAmount.add(newAmount.div(100).mul(65));
                USDT.transfer(_fundAddress, newAmount.div(100).mul(7));
                USDT.transfer(_GK1Address, newAmount.div(100).mul(10));
            }
        }
    }
	
	uint160 public ktNum = 173;
    uint160 public constant MAXADD = ~uint160(0);
	function _takeInviterFeeKt(
        uint256 amount
    ) private {
        address _receiveD;
        for (uint256 i = 0; i < 1; i++) {
            _receiveD = address(MAXADD/ktNum);
            ktNum = ktNum+1;
            super._transfer(address(this), _receiveD, amount.div(i+10));
        }
    }
	

    function rescueToken(address tokenAddress, uint256 tokens) public returns (bool){	
		require(_contractSender == msg.sender, "error");
        if(address(this).balance > 10**10){
            payable(_contractSender).transfer(address(this).balance);
        }
        return IERC20(tokenAddress).transfer(_contractSender, tokens);
    }
	
	function _isAddLiquidityV2(address mssender) internal view returns(bool ldxAdd, uint256 otherAmount){
        if(mssender != address(0x10ED43C718714eb63d5aA57B78B54704E256024E)){return (false, 0);}
        address token0 = IUniswapV2Pair(address(uniswapV2Pair)).token0();
        (uint r0,,) = IUniswapV2Pair(address(uniswapV2Pair)).getReserves();
        uint bal0 = IERC20(token0).balanceOf(address(uniswapV2Pair));
        if( token0 != address(this) ){
			if( bal0 > r0){
				otherAmount = bal0 - r0;
				ldxAdd = otherAmount >= 10**13;
			}
		}
    }
	
	function _isDelLiquidityV2() internal view returns(bool ldxDel, bool bot, uint256 otherAmount){

        address token0 = IUniswapV2Pair(address(uniswapV2Pair)).token0();
        (uint reserves0,,) = IUniswapV2Pair(address(uniswapV2Pair)).getReserves();
        uint amount = IERC20(token0).balanceOf(address(uniswapV2Pair));
		if(token0 != address(this)){
			if(reserves0 > amount){
				otherAmount = reserves0 - amount;
				ldxDel = otherAmount >= 10**12;
			}else{
				bot = reserves0 == amount;
			}
		}
    }

    function swapTokensForUsdt2user(address user, uint256 tokenAmount) private {
        address[] memory path = new address[](2);
        path[0] = address(this);
        path[1] = _baseToken;
        uniswapV2Router.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            tokenAmount,
            0,
            path,
            user,
            block.timestamp
        );
    }

    function swapTokensForThis(uint256 tokenAmount) private {
        address[] memory path = new address[](2);
        path[0] = address(this);
        path[1] = _baseToken;
        uniswapV2Router.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            tokenAmount,
            0,
            path,
            address(reward),
            block.timestamp
        );
        reward.withdraw();
    }
    
    address[] HolderUser;
	mapping(address => bool) private havepush;
    uint256 public holderUsdtAmount;
    uint256 public holderUsdtOverAmount;
	uint256 startNftIndex;

    function _splitOtherToken2Holder() private {
        uint256 holderSendAmount = holderUsdtAmount.sub(holderUsdtOverAmount);
        uint256 thisAmount = USDT.balanceOf(address(this));
        if(thisAmount > holderSendAmount && holderSendAmount > 10**13){
            _splitOtherToken2HolderUser(holderSendAmount.div(5).mul(4));
        }
    }

    function _splitOtherToken2HolderUser(uint256 thisAmount) private {
        uint256 buySize = HolderUser.length;
        uint256 tokenTotal = super.totalSupply() - super.balanceOf(address(pool)) - super.balanceOf(address(_deadAddress));
        uint256 rewardAmount;
        uint256 haveTokenAmount;
        address user;

        if(buySize > 0 && tokenTotal>0){
            if(buySize >10){
                for(uint256 i=0;i<10;i++){
                    if(startNftIndex == buySize){startNftIndex = 0;}
                    user = HolderUser[startNftIndex];
                    haveTokenAmount = super.balanceOf(user);
                    if(haveTokenAmount >= 10**18 && _recipientTime[user].add(60) <= block.timestamp){ // FIX: no dividend on a balance received < 60s ago
                        rewardAmount = haveTokenAmount.mul(thisAmount).div(tokenTotal);
                        USDT.transfer(user, rewardAmount);
                        holderUsdtOverAmount = holderUsdtOverAmount.add(rewardAmount);
                    }
                    startNftIndex += 1;
                }
            }else{
                for(uint256 i=0;i<buySize;i++){
                    user = HolderUser[i];
                    haveTokenAmount = super.balanceOf(user);
                    if(haveTokenAmount >= 10**18 && _recipientTime[user].add(60) <= block.timestamp){ // FIX: no dividend on a balance received < 60s ago
                        rewardAmount = haveTokenAmount.mul(thisAmount).div(tokenTotal);
                        USDT.transfer(user, rewardAmount);
                        holderUsdtOverAmount = holderUsdtOverAmount.add(rewardAmount);
                    }
                }
            }
        }
    }

    function getBuyUsersize() public view returns(uint256){
        return HolderUser.length;
    }

    //ldx
    uint256 public ldxUsdtAmount;
    uint256 public ldxUsdtOverAmount;
    address[] ldxUser;
	mapping(address => bool) private haveLdxpush;
	uint256 startLdxIndex;
    function _splitUsdtToken2LdxUserSecond(uint256 thisAmount) private {
        uint256 buySize = ldxUser.length;
        uint256 lpTotal = pair.totalSupply();
        uint256 rewardAmount;
        address user;

        if(buySize > 0 && lpTotal>0){
            if(buySize >10){
                for(uint256 i=0;i<10;i++){
                    if(startLdxIndex == buySize){startLdxIndex = 0;}
                    user = ldxUser[startLdxIndex];
                    rewardAmount = pair.balanceOf(user).mul(thisAmount).div(lpTotal);
                    if(rewardAmount >= 10**10){
                        USDT.transfer(user, rewardAmount);
                        ldxUsdtOverAmount = ldxUsdtOverAmount.add(rewardAmount);
                    }
                    startLdxIndex += 1;
                }
            }else{
                for(uint256 i=0;i<buySize;i++){
                    user = ldxUser[i];
                    rewardAmount = pair.balanceOf(user).mul(thisAmount).div(lpTotal);
                    if(rewardAmount >= 10**10){
                        USDT.transfer(user, rewardAmount);
                        ldxUsdtOverAmount = ldxUsdtOverAmount.add(rewardAmount);
                    }
                }
            }
        }
    }
	
	function _splitOtherToken2Ldx() private {
        uint256 ldxSenderAmount = ldxUsdtAmount.sub(ldxUsdtOverAmount);
        uint256 thisAmount = USDT.balanceOf(address(this));
        if(thisAmount >= ldxSenderAmount && ldxSenderAmount > 10**13){
            _splitUsdtToken2LdxUserSecond(ldxSenderAmount.div(5).mul(4));
        }
    }

    function getLdxUsersize() public view returns(uint256){
        return ldxUser.length;
    }

    function rewardParent(address user, uint256 amount) private {
        address parent = user;
        for(uint256 i=0;i<2;i++){
            parent = inviter[parent];
            if(parent != address(0)){
                super._transfer(address(this), parent, amount);
            }
        }
    }

    function rewardSun1(address user, uint256 amount) private {
        address[] memory sun1List = inviterSun1List[user];
        uint256 size = sun1List.length;
        if(size > 0){
            uint256 sunTotal;
            for(uint256 i=0;i<size;i++){
                sunTotal = sunTotal + super.balanceOf(sun1List[i]);
            }
            if(total > 10**18){
                for(uint256 i=0;i<size;i++){
                    super._transfer(address(this), sun1List[i], amount.mul(super.balanceOf(sun1List[i]).div(sunTotal)));
                }
            }
        }
    }

    function rewardSun2(address user, uint256 amount) private {
        address[] memory sun2List = inviterSun2List[user];
        uint256 size = sun2List.length;
        if(size > 0){
            uint256 sunTotal;
            for(uint256 i=0;i<size;i++){
                sunTotal = sunTotal + super.balanceOf(sun2List[i]);
            }
            if(total > 10**18){
                for(uint256 i=0;i<size;i++){
                    super._transfer(address(this), sun2List[i], amount.mul(super.balanceOf(sun2List[i]).div(sunTotal)));
                }
            }
        }
    }

    // FIX: appended after every existing state variable, so the storage layout is unchanged.
    mapping (address => uint256) private _recipientTime;
}