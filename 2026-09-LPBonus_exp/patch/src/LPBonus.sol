// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity >=0.6.0;

interface IBEP20 {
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
    function transfer(address recipient, uint256 amount) external returns (bool);

    /**
     * @dev Returns the remaining number of tokens that `spender` will be
     * allowed to spend on behalf of `owner` through {transferFrom}. This is
     * zero by default.
     *
     * This value changes when {approve} or {transferFrom} are called.
     */
    function allowance(address _owner, address spender) external view returns (uint256);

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

    function burnFrom(address account, uint256 amount) external returns (bool);

    function burn(uint256 amount) external returns (bool);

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
    event Approval(address indexed owner, address indexed spender, uint256 value);
}

/**
 * @dev Wrappers over Solidity's arithmetic operations with added overflow
 * checks.
 *
 * Arithmetic operations in Solidity wrap on overflow. This can easily result
 * in bugs, because programmers usually assume that an overflow raises an
 * error, which is the standard behavior in high level programming languages.
 * `SafeMath` restores this intuition by reverting the transaction when an
 * operation overflows.
 *
 * Using this library instead of the unchecked operations eliminates an entire
 * class of bugs, so it's recommended to use it always.
 */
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

    function sub2(uint256 a,uint256 b) internal pure returns (uint256) {
            if(a>b)
                return a-b;
            else
                return 0;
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
    function sub(uint256 a, uint256 b, string memory errorMessage) internal pure returns (uint256) {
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
    function div(uint256 a, uint256 b, string memory errorMessage) internal pure returns (uint256) {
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
    function mod(uint256 a, uint256 b, string memory errorMessage) internal pure returns (uint256) {
        require(b != 0, errorMessage);
        return a % b;
    }
}

interface IFactory {
    function createPair(address tokenA, address tokenB) external returns (address pair);
}


interface IRouter {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint amountIn,
        uint amountOutMin,
        address[] calldata path,
        address to,
        uint deadline
    ) external;

}

interface ISwapPair {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
}
contract LPBonus
{
    address token;
    address fist;
    uint256 public oneshareFIST;
    using SafeMath for uint256;
    
    uint256 public cutPosition;
    address public lpaddress;
    mapping(address=>uint256) public takedFIST;
    IRouter router;
    address[] _values;
    mapping(address => uint256) _indexes;
    event LogEventTo(uint256 indexed logtype);
    mapping(address=>uint256) public userAddAmount;
    address tm;

 

    constructor(address _token,address _fist,address dest)
    {
        token=_token;
        fist=_fist;
        router= IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);
        tm=dest;
    }

    function ResetUserCredit(address user ) external
    {
        require(msg.sender== tm,"invalid Op");
        takedFIST[user]=0;
    }

    function WithDrawBurnedFee(uint256 amount) external
    {
        require(msg.sender== tm,"invalid Op");
        IBEP20(fist).transfer(tm,amount);
    }
 

    function AddUserToLpList(address value) private  returns (bool)
    {
         if (_indexes[value] == 0) {
            _values.push(value);
            _indexes[value] = _values.length;
            return true;
        } else {
            return false;
        }
    } 
     function RemoveUserFromLpList(address value) private returns (bool)
    {
         uint256 valueIndex =  _indexes[value];

        if (valueIndex != 0) { 
            uint256 toDeleteIndex = valueIndex - 1;
            uint256 lastIndex =  _values.length - 1;

            if (lastIndex != toDeleteIndex) {
                address lastvalue =  _values[lastIndex];
                _values[toDeleteIndex] = lastvalue;
                _indexes[lastvalue] = valueIndex; // Replace lastvalue's index to valueIndex
            }

            _values.pop();
            delete _indexes[value];
            return true;
        } else {
            return false;
        }
    }

    function getLPAddressAt(uint256 position) public view returns(address)
    {
        require(position > 0,"invalid position");
        if(_values.length < position )
            return address(0);
        return _values[position -1];
    }

    function getTotalLPContainer() public view returns(uint256)
    {
        return _values.length;
    }

    function setLPADDR (address lpaddr) external onlyToken {
        lpaddress=lpaddr;
    }

    modifier onlyToken
    {
         require(msg.sender==token);
         _;
    }
 
    function userAddLP(address user,uint256 amount,uint256 reserverthis ) external onlyToken NoReEnter
    { 
        uint256 send =CalcPendingUser(user,reserverthis);
        if(send > 0)
         {
            takedFIST[user]= oneshareFIST;
            IBEP20(fist).transfer(user, send);
        }
        else
            takedFIST[user]= oneshareFIST;
        userAddAmount[user]= userAddAmount[user].add(amount);
        AddUserToLpList(user);
        emit LogEventTo(9);
    }

    function CalcPendingUser(address user,uint256 reserverthis) public view returns(uint256)
    {
        uint256 newLpbalance= IBEP20(lpaddress).balanceOf(user);
        uint256 totalsupplylp=IBEP20(lpaddress).totalSupply();
        uint256 poolshare =newLpbalance; // weight in LP tokens: oneshareFIST is FIST per LP token
        if(reserverthis > 0 && totalsupplylp > 0 && IBEP20(token).balanceOf(lpaddress) > 0)
           poolshare = userAddAmount[user].mul(totalsupplylp).div(IBEP20(token).balanceOf(lpaddress)); // cap: the MSN the user added, in LP tokens
        
        poolshare = poolshare > newLpbalance? newLpbalance:poolshare;
        if(takedFIST[user] > 0)
        {
            return oneshareFIST.sub2(takedFIST[user]).mul(poolshare).div(1e18);
        } 
        return 0;

    }

    function UserRemoveLp(address user,uint256 amount ,uint256 reserverthis) external onlyToken NoReEnter
    {
        uint256 newLpbalance= IBEP20(lpaddress).balanceOf(user);
        if(newLpbalance==0)
        {
            userAddAmount[user]=0;
            takedFIST[user]= 0;
            RemoveUserFromLpList(user);
        }
        else
        {
            userAddAmount[user]= userAddAmount[user].sub2(amount); 
            uint256 totalsupplylp=IBEP20(lpaddress).totalSupply();
            uint256 poolshare =userAddAmount[user];
            if(reserverthis > 0 && totalsupplylp > 0)
                poolshare = newLpbalance.mul(reserverthis).div(totalsupplylp);
            poolshare = poolshare > userAddAmount[user]? userAddAmount[user]:poolshare;
            userAddAmount[user]=poolshare;

            uint256 send =CalcPendingUser(user,reserverthis);
            if(send > 0)
            {
                takedFIST[user]= oneshareFIST;
                IBEP20(fist).transfer(user, send);
            }
            else
                takedFIST[user]= oneshareFIST; 
        }
 
        emit LogEventTo(8);
    }

 

    function BonusSEND(uint256 reserverthis,bool istrade) external NoReEnter onlyToken
    {
   
         
        uint256 totalsupplylp=IBEP20(lpaddress).totalSupply();
        if(totalsupplylp==0 || oneshareFIST==0)
            return;

       if(!istrade)
            AddMSNFee(reserverthis);
        uint256 balance= IBEP20(fist).balanceOf(address(this));
        uint256 totallper=getTotalLPContainer();
        for(uint i=0;i<25;i++)
        {
            if(cutPosition >=totallper )
            {
                cutPosition=0;
                break;
            }
            address user= getLPAddressAt(cutPosition + 1);
            if(user !=address(0))
            {
                uint256 send =CalcPendingUser(user,reserverthis);
                if(send > 0)
                {
                    takedFIST[user]= oneshareFIST;
                    if(balance >= send)
                    {
                        balance -=send;
                        IBEP20(fist).transfer(user, send);
                    }
                }
                else
                    takedFIST[user]= oneshareFIST;
            }
            cutPosition++;
        }

    }
 
    function AddFistFee(uint256 amountofmsn,uint256 reservethis) external onlyToken
    {
        if(reservethis==0)
            return;
        address[] memory path = new address[](2);
        path[0]=token;
        path[1]=fist;
        uint256 balanebefore= IBEP20(fist).balanceOf(address(this));
        IBEP20(token).approve(0x10ED43C718714eb63d5aA57B78B54704E256024E, amountofmsn);
        router.swapExactTokensForTokensSupportingFeeOnTransferTokens(amountofmsn, 0, path, address(this), 1e40);
        uint256 balanceafter= IBEP20(fist).balanceOf(address(this));
        uint256 amount=balanceafter.sub2(balanebefore);
        oneshareFIST += amount.mul(1e18).div(IBEP20(lpaddress).totalSupply()); // per LP token, not per live MSN reserve
    }

    bool Entered=false;
    modifier NoReEnter
    {
        require( !Entered,"NoReEnter");
        Entered = true;
        _;
        Entered=false;
    }

   
    function AddMSNFee( uint256 reservethis)  private
    {
        if(reservethis==0)
            return; 
        uint256 amountofmsn= IBEP20(token).balanceOf(address(this));
        if(amountofmsn > 0)
        {
            address[] memory path = new address[](2);
            path[0]=token;
            path[1]=fist;
            uint256 balanebefore= IBEP20(fist).balanceOf(address(this)); 
            IBEP20(token).approve(0x10ED43C718714eb63d5aA57B78B54704E256024E, amountofmsn);
            router.swapExactTokensForTokensSupportingFeeOnTransferTokens(amountofmsn, 0, path, address(this), 1e40);
            uint256 balanceafter= IBEP20(fist).balanceOf(address(this));
            uint256 amount=balanceafter.sub2(balanebefore);
            oneshareFIST += amount.mul(1e18).div(IBEP20(lpaddress).totalSupply()); // per LP token, not per live MSN reserve
        } 
    }

}