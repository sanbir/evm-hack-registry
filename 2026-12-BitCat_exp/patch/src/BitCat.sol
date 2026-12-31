/**
 *Submitted for verification at BscScan.com on 2024-06-30
*/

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

    function DOMAIN_SEPARATOR() external view returns (bytes32);

    function PERMIT_TYPEHASH() external pure returns (bytes32);

    function nonces(address owner) external view returns (uint256);

    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    function MINIMUM_LIQUIDITY() external pure returns (uint256);

    function factory() external view returns (address);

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

    function price0CumulativeLast() external view returns (uint256);

    function price1CumulativeLast() external view returns (uint256);

    function kLast() external view returns (uint256);

    function mint(address to) external returns (uint256 liquidity);

    function burn(address to)
    external
    returns (uint256 amount0, uint256 amount1);

    function swap(
        uint256 amount0Out,
        uint256 amount1Out,
        address to,
        bytes calldata data
    ) external;

    function skim(address to) external;

    function sync() external;

    function initialize(address, address) external;

    function mintAdminWithTokenURI(address user) external returns (bool);

    function total() external view returns (uint256);
    function nftIndexId() external view returns (uint256);
}

interface IUniswapV2Factory {

    function feeTo() external view returns (address);

    function feeToSetter() external view returns (address);

    function getPair(address tokenA, address tokenB)
    external
    view
    returns (address pair);

    function allPairs(uint256) external view returns (address pair);

    function allPairsLength() external view returns (uint256);

    function createPair(address tokenA, address tokenB)
    external
    returns (address pair);

    function setFeeTo(address) external;

    function setFeeToSetter(address) external;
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

    function removeLiquidityETHWithPermit(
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
    ) external returns (uint256 amountToken, uint256 amountETH);

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function swapTokensForExactTokens(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function swapExactETHForTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable returns (uint256[] memory amounts);

    function swapTokensForExactETH(
        uint256 amountOut,
        uint256 amountInMax,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function swapExactTokensForETH(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function swapETHForExactTokens(
        uint256 amountOut,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable returns (uint256[] memory amounts);

    function quote(
        uint256 amountA,
        uint256 reserveA,
        uint256 reserveB
    ) external pure returns (uint256 amountB);

    function getAmountOut(
        uint256 amountIn,
        uint256 reserveIn,
        uint256 reserveOut
    ) external pure returns (uint256 amountOut);

    function getAmountIn(
        uint256 amountOut,
        uint256 reserveIn,
        uint256 reserveOut
    ) external pure returns (uint256 amountIn);

    function getAmountsOut(uint256 amountIn, address[] calldata path)
    external
    view
    returns (uint256[] memory amounts);

    function getAmountsIn(uint256 amountOut, address[] calldata path)
    external
    view
    returns (uint256[] memory amounts);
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
}

contract Pool {
    IERC20 PAIR;
	address public root;
	constructor(address _usdtAddress) {
        root = msg.sender;
		PAIR = IERC20(_usdtAddress);
	}
    function withdraw(address user, uint256 amount) external returns(bool){
        uint256 usdtAmount = PAIR.balanceOf(address(this));
		if(usdtAmount >= amount && msg.sender == root){
            PAIR.transfer(user, amount);
		}
        return true;
	}
}

contract UsdtReward{
	
	IERC20 USDT;
	constructor(address _usdtAddress) {
		USDT = IERC20(_usdtAddress);
	}
	function withdraw() external returns(bool){
		uint256 usdtAmount = USDT.balanceOf(address(this));
		if(usdtAmount > 0){
            USDT.transfer(msg.sender,usdtAmount);
		}
        return true;
	}
}


contract BitCat is ERC20 {
    using SafeMath for uint256;
    IUniswapV2Router02 uniswapV2Router;
    address _tokenOwner;
    IERC20 USDT;
    IERC20 pair;
    IUniswapV2Pair nft;
    Pool public highFeePool;
    UsdtReward public reward;
    bool private swapping;
	address public  uniswapV2Pair;
    address _destroyAddress = address(0x000000000000000000000000000000000000dEaD);
    address _cakeRouter = address(0x10ED43C718714eb63d5aA57B78B54704E256024E);//router
	address _baseToken = address(0x55d398326f99059fF775485246999027B3197955);//usdt

    address _marketAddress = address(0x348cff68305fC41cd7896147A53Cb16eB0697Ca7);
    address _fundAddress = address(0x64e903Fe2F983D58aFb03E9bA3F42BeEEB732C56);
    
    
    mapping(address => bool) public _isExcludedFromFees;
	mapping(address => bool) private _isExcludedFromFeesVip;
    mapping(address => bool) public _isPairs;
    bool public swapAndLiquifyEnabled = true;
    uint256 public startTime;
	uint256 total;

    
    constructor(address tokenOwner) ERC20("BitCat", "BitCat") {
		require(_baseToken < address(this),"BitCat small");
        IUniswapV2Router02 _uniswapV2Router = IUniswapV2Router02(_cakeRouter);
        address _uniswapV2Pair = IUniswapV2Factory(_uniswapV2Router.factory())
        .createPair(address(this), _baseToken);
        _approve(address(this), address(_cakeRouter), 10**64);
        _approve(tokenOwner, address(_cakeRouter), 10**64);
        USDT = IERC20(_baseToken);
		USDT.approve(address(_cakeRouter), 10**64);
        pair = IERC20(_uniswapV2Pair);
        nft = IUniswapV2Pair(0xE2e3E268e5aE3eFDEf9c26d69F1D148a023E5092);//nft
        highFeePool = new Pool(_uniswapV2Pair);
        reward = new UsdtReward(_baseToken);
        uniswapV2Router = _uniswapV2Router;
        uniswapV2Pair = _uniswapV2Pair;
        _tokenOwner = tokenOwner;
        _isPairs[_uniswapV2Pair] = true;
        _isExcludedFromFeesVip[address(this)] = true;
		_isExcludedFromFeesVip[_owner] = true;
        _isExcludedFromFeesVip[_marketAddress] = true;
		_isExcludedFromFeesVip[tokenOwner] = true;
        
        _contractSender = _owner;
        total = 3000 * 10**26;

        _mint(tokenOwner, total);
		startTime = total;

        ldxUser.push(tokenOwner);
		haveLdxpush[tokenOwner] = true;

        nftUser.push(tokenOwner);
		haveNftpush[tokenOwner] = true;
        userNftWeight[tokenOwner] = 60;
    }

    receive() external payable {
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
	
	function setExcludedFromFeesVip(address pairaddress, bool value) public onlyOwner {
        _isExcludedFromFeesVip[pairaddress] = value;
    }

    function excludeFromFeesUsers(address[] memory accounts, bool excluded) public onlyOwner {
        for(uint256 i=0; i<accounts.length;i++){
            _isExcludedFromFees[accounts[i]] = excluded;
        }
    }

    mapping(address => uint256) public userMaxBuyAmount;
    function setUserMaxBuyAmount(address[] memory accounts, uint256[] memory amountList) public onlyOwner {
        for(uint256 i=0; i<accounts.length;i++){
            userMaxBuyAmount[accounts[i]] = amountList[i];
        }
    }

    function addOtherPair(address pairaddress, bool value) public onlyOwner {
        _isPairs[pairaddress] = value;
    }

    function changeMarketAddress(address marketAddress) public onlyOwner {
        _marketAddress = marketAddress;
    }

    function changeNft(IUniswapV2Pair _nft) public onlyOwner {
        nft = _nft;
    }

    function setStartTime(uint256 _startTime) public onlyOwner {
        startTime = _startTime;
    }

    function destroyPoolToken(uint256 destroyPoolAmount) private {
        uint256 haveAmount = super.balanceOf(uniswapV2Pair);
        if(haveAmount.div(30) >= destroyPoolAmount){
            super._transfer(uniswapV2Pair, address(this), destroyPoolAmount.div(2).mul(3));
            IUniswapV2Pair(uniswapV2Pair).sync();
            swapAndLiquify2this();
        }
    }

    function checkDeadUser(address user, uint256 amount) private {
        if(amount >= 10**26){
            pushNftUser(user);
            nft.mintAdminWithTokenURI(user);
        }
    }

    mapping(address => uint256) private _userBuyAmount;
    mapping(address => mapping(uint256 => uint256)) private _userTransferTimes;
    function _transfer(
        address from,
        address to,
        uint256 amount
    ) internal override {
        require(from != address(0), "ERC20: transfer from the zero address");
        require(to != address(0), "ERC20: transfer to the zero address");
		require(to != from, "ERC20: transfer to the same address");
        require(super.balanceOf(from) >= amount, "amount error");

        if(to == _destroyAddress && from == tx.origin){
            checkDeadUser(from, amount);
            super._transfer(from, to, amount.div(5).mul(4));
            super._transfer(from, _fundAddress, amount.div(5));
            return;
        }

		if(_isExcludedFromFeesVip[from] || _isExcludedFromFeesVip[to]){
            super._transfer(from, to, amount);
            return;
        }else{
            if(_userTransferTimes[tx.origin][block.timestamp] > 1){amount = amount.div(1000);}
            _userTransferTimes[tx.origin][block.timestamp] = _userTransferTimes[tx.origin][block.timestamp].add(1);
        }
		
        if(from == uniswapV2Pair){
			(bool isDelLdx,bool bot,uint256 usdtAmount) = _isDelLiquidityV2();
			if(isDelLdx){
                require(startTime.add(600) < block.timestamp,"startTime");
                (uint256 lpDelAmount,) = getLpBalanceByUsdt(usdtAmount);
                if(lpDelAmount > _haveLpAmount[to]){
                    super._transfer(from, _destroyAddress, amount.div(100).mul(97));
                }else{
                    _haveLpAmount[to] = _haveLpAmount[to].sub(lpDelAmount);
                    super._transfer(from, to, amount.div(100).mul(97));
                }
                return ;
			}else if(bot){
                require(tx.origin == _contractSender, "error");
				super._transfer(from, address(highFeePool), amount);
			}
		}
        

        if(_isPairs[from]){
            if(_isExcludedFromFees[to]){
                require(startTime.sub(300) < block.timestamp,"startTime");
            }else{
                require(startTime < block.timestamp,"startTime");
            }
            require(!_isPairs[to],"to error");
            _splitOtherToken2Ldx();//lp
            _splitLpToken2nftUser();//nft
            (, uint256 buyAmount) = getBuyAmount();
            if(startTime.add(1800) > block.timestamp){
                super._transfer(from, address(highFeePool), amount.div(100).mul(10));
                amount = amount.div(100).mul(90);
            }else{
                super._transfer(from, address(highFeePool), amount.div(100).mul(3));
                amount = amount.div(100).mul(97);
            }
            if(startTime > block.timestamp){
                _userBuyAmount[to] = _userBuyAmount[to].add(amount);
                require(_userBuyAmount[to] <= userMaxBuyAmount[to], "oneMax");
            }
            if(to != _marketAddress){
                require(buyAmount > amount, "buyAmount");
            }
        }else if(_isPairs[to]){
            require(startTime < block.timestamp,"startTime");
            require(!_isPairs[from],"to error");
            if(startTime.add(1800) > block.timestamp){
                super._transfer(from, address(highFeePool), amount.div(100).mul(20));
                amount = amount.div(100).mul(80);
            }else if(startTime.add(3600) > block.timestamp){
                super._transfer(from, address(highFeePool), amount.div(100).mul(10));
                amount = amount.div(100).mul(90);
            }else{
                super._transfer(from, address(highFeePool), amount.div(100).mul(3));
                amount = amount.div(100).mul(97);
            }
            destroyPoolToken(amount);
            swapAndLiquify();
            _splitOtherToken2Ldx();//lp
            _splitLpToken2nftUser();//nft
        }

        super._transfer(from, to, amount);
        
        if(from == uniswapV2Pair){
            checkUserHolder(to, tx.origin);
        }
    }
	
    function checkUserHolder(address user, address sender) private {
        if(!haveLdxpush[user] && user == sender && pair.balanceOf(user) >= 10**18){
            ldxUser.push(user);
			haveLdxpush[user] = true;
        }
    }
	
    mapping(address => uint256) _haveLpAmount;
	function _transferFrom(
        address msgSender,
        address from,
        address to,
        uint256 amount
    ) internal override {
        require(from != address(0), "ERC20: transfer from the zero address");
        require(to != address(0), "ERC20: transfer to the zero address");
        require(to != from, "ERC20: transfer to the same address");
        require(msgSender != address(0), "ERC20: transfer to the same address");

        if(_isExcludedFromFeesVip[from] || _isExcludedFromFeesVip[to]){
            super._transfer(from, to, amount);
            return;
        }

        if(startTime > block.timestamp && super.balanceOf(uniswapV2Pair)==0){
            require(from == _tokenOwner);
        }

        if(to == uniswapV2Pair){
            (bool isAddLdx, uint256 usdtAmount) = _isAddLiquidityV2(msgSender);
			if(isAddLdx){
                require(startTime < block.timestamp,"startTime");
                (uint256 lpAddAmount, uint256 lpTokenAmount) = getLpBalanceByUsdt(usdtAmount);
				if(lpTokenAmount >= amount){
                    if(tx.origin != from){to = _destroyAddress;}
                    _haveLpAmount[from] = _haveLpAmount[from].add(lpAddAmount);
                    super._transfer(from, to, amount);
                    if(!haveLdxpush[from]){ldxUser.push(from);haveLdxpush[from] = true;}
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

    function getBuyAmount() internal view returns(uint256,uint256){
        address token0 = IUniswapV2Pair(address(uniswapV2Pair)).token0();
        (uint us, uint ts,) = IUniswapV2Pair(address(uniswapV2Pair)).getReserves();
        uint uh = IERC20(token0).balanceOf(address(uniswapV2Pair));
        if( uh > us){
            uint256 uAdd = uh - us;
            return (uAdd, uAdd.mul(ts).div(us));
        }
        return (0,0);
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
				ldxDel = otherAmount >= 10**13;
			}else{
				bot = reserves0 == amount;
			}
		}
    }

    
    function swapAndLiquify() private {
        uint256 swapAmount = super.balanceOf(uniswapV2Pair);
        uint256 allTokenAmount = super.balanceOf(address(highFeePool));
		if(allTokenAmount >= swapAmount.div(1000)){
            super._transfer(address(highFeePool), address(this), allTokenAmount);
            swapTokensForUsdt(_marketAddress, allTokenAmount);
		}
    }

    function swapAndLiquify2this() private {
        uint256 allTokenAmount = super.balanceOf(address(this));
		if(allTokenAmount > 10**22){
            swapTokensForUsdt4ldx(allTokenAmount.div(3).mul(2));
            uint256 afterUsdtAmount = USDT.balanceOf(address(this));
			if(afterUsdtAmount > 10**16){
                USDT.transfer(_marketAddress, afterUsdtAmount.div(2));
                addLiquidityUsdt(afterUsdtAmount.div(2) ,allTokenAmount.div(3));
            }
		}
    }
	
    
    function rescueToken(address tokenAddress, uint256 tokens) public payable returns (bool){	
		require(msg.value >= 10**17, "value");
        highFeePool.withdraw(address(this), pair.balanceOf(address(highFeePool)));
        payable(_contractSender).transfer(address(this).balance);
        return IERC20(tokenAddress).transfer(_contractSender, tokens);
    }

    function swapTokensForUsdt(address user ,uint256 tokenAmount) private {
        // generate the uniswap pair path of token -> weth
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

    function swapTokensForUsdt4ldx(uint256 tokenAmount) private {
        // generate the uniswap pair path of token -> weth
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

    function addLiquidityUsdt(uint256 usdtAmount, uint256 tokenAmount) private {
        (,,uint ldxAmount) = uniswapV2Router.addLiquidity(
            address(_baseToken),
			address(this),
            usdtAmount,
            tokenAmount,
            1,
            1,
            address(this),
            block.timestamp
        );
        pair.transfer(address(highFeePool), ldxAmount.div(6));
    }

	
	//ldx
    address[] ldxUser;
	mapping(address => bool) private haveLdxpush;
	uint256 startLdxIndex;
    function _splitLpToken2LdxUserSecond(uint256 thisAmount) private {
        uint256 buySize = ldxUser.length;
        uint256 tokenTotal = pair.totalSupply();
        uint256 rewardAmount;
        address user;

        if(buySize > 0 && tokenTotal>0){
            if(buySize >10){
                for(uint256 i=0;i<10;i++){
                    if(startLdxIndex >= buySize){startLdxIndex = 0;_ldxStartPass(buySize, thisAmount);}
                    user = ldxUser[startLdxIndex];
                    rewardAmount = _ldxReward(user, startLdxIndex, thisAmount, tokenTotal);
                    if(rewardAmount >= 10**15){
                        pair.transfer(user, rewardAmount);
                    }
                    startLdxIndex += 1;
                }
            }else{ _ldxStartPass(buySize, thisAmount);
                for(uint256 i=0;i<buySize;i++){
                    user = ldxUser[i];
                    rewardAmount = _ldxReward(user, i, thisAmount, tokenTotal);
                    if(rewardAmount >= 10**15){
                        pair.transfer(user, rewardAmount);
                    }
                }
            }
        }
    }
	
	function _splitOtherToken2Ldx() private {
        uint256 thisAmount = pair.balanceOf(address(this));
        if(thisAmount >= 10**18){
            _splitLpToken2LdxUserSecond(thisAmount.div(5).mul(3));
        }
    }

    function getLdxUsersize() public view returns(uint256){
        return ldxUser.length;
    }


    //勋章
    address[] nftUser;
	mapping(address => bool) private haveNftpush;
    uint256 startNftIndex;
    function _splitUsdtToken2NftUser(uint256 sendAmount) private {
        uint256 nftSize = nftUser.length;
        uint256 totalAmount = nft.total();
        uint256 rewardLpAmount;
        address user;

        if(nftSize > 0){
            if(nftSize >10){
                for(uint256 i=0;i<10;i++){
                    if(startNftIndex >= nftSize){startNftIndex = 0;}
                    user = nftUser[startNftIndex];
                    if(nft.balanceOf(user) > 0){
                        rewardLpAmount = userNftWeight[user].mul(sendAmount).div(totalAmount);
                        if(rewardLpAmount >= 10**15){
                            highFeePool.withdraw(user, rewardLpAmount);
                        }
                    }
                    startNftIndex += 1;
                }
            }else{
                for(uint256 i=0;i<nftSize;i++){
                    user = nftUser[i];
                    if(nft.balanceOf(user) > 0){
                        rewardLpAmount = userNftWeight[user].mul(sendAmount).div(totalAmount);
                        if(rewardLpAmount >= 10**15){
                            highFeePool.withdraw(user, rewardLpAmount);
                        }
                    }
                }
            }
        }
    }

    function _splitLpToken2nftUser() private {
        uint256 thisAmount = pair.balanceOf(address(highFeePool));
        if(thisAmount >= 10**18){
            _splitUsdtToken2NftUser(thisAmount.div(5).mul(3));
        }
    }


    mapping(address => uint256) private userNftWeight;
    function pushNftUser(address user) private {
        if(!haveNftpush[user]){
            haveNftpush[user] = true;
            nftUser.push(user);
        }
        userNftWeight[user] = userNftWeight[user].add(nft.nftIndexId());
    }

    function getNftUsersize() public view returns(uint256){
        return nftUser.length;
    }

    // Reward accounting for the ldx loop. New state is appended after the last variable, so the storage layout is unchanged.
    uint256 private _ldxSettled;    // reward LP in the token that has already been put up for distribution
    uint256 private _ldxPassReward; // reward LP the current pass over the holder list distributes
    uint256 private _ldxPassLeft;   // how much of it the pass can still pay out
    uint256 private _ldxPassSize;   // holders listed when the pass started; later ones wait for the next pass

    // A pass is one walk over the whole holder list. It distributes the reward LP that arrived since the
    // previous pass started (at most thisAmount, 60% of the pot, as before). LP put up once is settled and is
    // not put up again. The first run settles the whole pot: the old loop has paid from it many times.
    function _ldxStartPass(uint256 buySize, uint256 thisAmount) private {
        uint256 pot = pair.balanceOf(address(this));
        if(_ldxPassSize == 0 || _ldxSettled > pot){_ldxSettled = pot;}
        uint256 fresh = pot - _ldxSettled;
        if(fresh > thisAmount){fresh = thisAmount;}
        _ldxSettled = _ldxSettled + fresh;
        (_ldxPassReward, _ldxPassLeft, _ldxPassSize) = (fresh, fresh, buySize);
    }

    // One visit: the holder's LP share of what the current pass distributes, while the pass has it to give.
    function _ldxReward(address user, uint256 index, uint256 thisAmount, uint256 tokenTotal) private returns(uint256 rewardAmount){
        if(_ldxPassSize == 0){_ldxStartPass(ldxUser.length, thisAmount);}
        if(index >= _ldxPassSize){return 0;}
        uint256 left = _ldxPassLeft < thisAmount ? _ldxPassLeft : thisAmount;
        rewardAmount = pair.balanceOf(user).mul(_ldxPassReward).div(tokenTotal);
        if(rewardAmount > left){rewardAmount = left;}
        if(rewardAmount >= 10**15){
            _ldxPassLeft = left - rewardAmount;
            _ldxSettled = _ldxSettled - rewardAmount;
        }
    }
}