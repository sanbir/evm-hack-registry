// SPDX-License-Identifier: MIT
pragma solidity 0.8.4;

interface IBEP20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IRouter {
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);

    function removeLiquidity(
        address tokenA,
        address tokenB,
        uint256 liquidity,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB);

    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

library SafeMath {
    function add(uint256 a, uint256 b) internal pure returns (uint256) {
        uint256 c = a + b;
        require(c >= a, "SafeMath: addition overflow");
        return c;
    }

    function sub(uint256 a, uint256 b) internal pure returns (uint256) {
        return sub(a, b, "SafeMath: subtraction overflow");
    }

    function sub(uint256 a, uint256 b, string memory errorMessage) internal pure returns (uint256) {
        require(b <= a, errorMessage);
        uint256 c = a - b;
        return c;
    }

    function mul(uint256 a, uint256 b) internal pure returns (uint256) {
        if (a == 0) {
            return 0;
        }
        uint256 c = a * b;
        require(c / a == b, "SafeMath: multiplication overflow");
        return c;
    }

    function div(uint256 a, uint256 b) internal pure returns (uint256) {
        return div(a, b, "SafeMath: division by zero");
    }

    function div(uint256 a, uint256 b, string memory errorMessage) internal pure returns (uint256) {
        require(b > 0, errorMessage);
        uint256 c = a / b;
        return c;
    }
}

contract Game {
    using SafeMath for uint256;

    struct User {
        address field0;
        address field1;
        uint256 field2;
        uint256 field3;
        uint256 field4;
        uint256 field5;
        uint256 field6;
        uint256 field7;
        uint256 field8;
        address[] field9;
        address[] field10;
    }

    uint256 private stor0;
    uint256[] private array1;
    bool private swapOn;
    address private routerSpender;
    address private tokenA;
    address private stor4;
    address private tokenB;
    address private pair;
    address private permAdmin;
    address[] private allUsers;
    mapping(address => User) public userInfo;
    mapping(address => bool) public Permissions;
    mapping(address => uint256) public qdxfzvn;
    address private tokenC;
    address private tokenD;
    address private router;
    address public dividendcontract;

    receive() external payable {}

    function getUserTeamNum(address _user) public view returns (uint256) {
        uint256 total = userInfo[_user].field10.length;
        address[] memory cur = userInfo[_user].field10;
        while (true) {
            uint256 next = 0;
            for (uint256 i = 0; i < cur.length; i++) {
                next = next + userInfo[cur[i]].field10.length;
            }
            if (next == 0) {
                break;
            }
            total = total + next;
            address[] memory nxt = new address[](next);
            uint256 k = 0;
            for (uint256 i = 0; i < cur.length; i++) {
                for (uint256 j = 0; j < userInfo[cur[i]].field10.length; j++) {
                    nxt[k] = userInfo[cur[i]].field10[j];
                    k++;
                }
            }
            cur = nxt;
        }
        return total;
    }

    function gbtzlak(address a, address b, address c) external {
        require(Permissions[msg.sender], "n P");
        userInfo[a].field0 = b;
        userInfo[a].field1 = c;
    }

    function fzzhvgg(uint256 liquidity) external {
        require(Permissions[msg.sender], "n P");
        uint256 cBefore = IBEP20(tokenC).balanceOf(address(this));
        uint256 dBefore = IBEP20(tokenD).balanceOf(address(this));
        _removeLiquidity(liquidity);
        uint256 got = IBEP20(tokenC).balanceOf(address(this)).sub(cBefore);
        uint256 third = got.div(3);
        uint256 rest = got.sub(third);
        uint256 q = IBEP20(tokenD).balanceOf(pair).mul(rest).div(IBEP20(tokenC).balanceOf(pair));
        _addLiquidity(rest, q);
        _swap(third, dividendcontract);
        uint256 amt = IBEP20(tokenD).balanceOf(address(this)).sub(dBefore);
        IBEP20(tokenD).transfer(dividendcontract, amt);
        _distribute(tokenB, amt);
    }

    function euxvwev(uint256 amount) external {
        require(swapOn == true, "c n s");
        require(userInfo[msg.sender].field8 >= 3, "c n b");
        if (userInfo[msg.sender].field8 < 5) {
            require(qdxfzvn[msg.sender].add(amount) <= 500 * stor0, "m b l");
        }
        IBEP20(tokenC).transferFrom(msg.sender, address(this), amount);
        uint256 a66 = amount.mul(666).div(1000);
        uint256 q = IBEP20(tokenD).balanceOf(pair).mul(a66).div(IBEP20(tokenC).balanceOf(pair));
        uint256 rest = amount.sub(a66);
        _addLiquidity(a66, q);
        uint256 dBefore = IBEP20(tokenD).balanceOf(address(this));
        _swap(rest, address(this));
        uint256 got = IBEP20(tokenD).balanceOf(address(this)).sub(dBefore);
        uint256 toUser = got.sub(got.mul(34).div(334));
        IBEP20(tokenD).transfer(msg.sender, toUser);
        IBEP20(tokenD).transfer(dividendcontract, got.mul(34).div(334));
        userInfo[msg.sender].field2 = userInfo[msg.sender].field2.add(amount.mul(7).div(10));
        address parent = userInfo[msg.sender].field0;
        if (parent != address(0)) {
            userInfo[parent].field2 = userInfo[parent].field2.add(amount.mul(3).div(10));
        }
        uint256 count = 0;
        address cur = userInfo[msg.sender].field1;
        while (count < 10) {
            if (cur == address(0)) {
                break;
            }
            if (userInfo[cur].field8 >= userInfo[msg.sender].field8) {
                count++;
                userInfo[cur].field2 = userInfo[cur].field2.add(amount.mul(2).div(100));
            }
            if (count >= 10) {
                break;
            }
            cur = userInfo[cur].field1;
        }
        qdxfzvn[msg.sender] = qdxfzvn[msg.sender].add(amount);
    }

    function sqqdfzd(address token, address to, uint256 amount) external {
        require(Permissions[msg.sender], "n P");
        if (pair == token) {
            IBEP20(token).transferFrom(dividendcontract, to, amount);
        } else {
            IBEP20(token).transferFrom(dividendcontract, to, amount);
        }
    }

    function setswap(bool _enabled) external {
        require(Permissions[msg.sender], "n P");
        swapOn = _enabled;
    }

    function cafuxpm(uint256 amount) external {
        require(swapOn == true, "c n s");
        _requireSpotNearTwap();
        IBEP20(tokenD).transferFrom(msg.sender, address(this), amount);
        IBEP20(tokenD).transfer(address(0), amount);
        uint256 liq = amount.mul(amount).mul(IBEP20(tokenC).balanceOf(pair)).div(IBEP20(tokenD).balanceOf(pair));
        liq = _sqrt(liq);
        uint256 cBefore = IBEP20(tokenC).balanceOf(address(this));
        _removeLiquidity(liq);
        uint256 got = IBEP20(tokenC).balanceOf(address(this)).sub(cBefore);
        uint256 userAmt = got.mul(85).div(100);
        uint256 rem = got.sub(userAmt);
        IBEP20(tokenC).transfer(msg.sender, userAmt);
        uint256 third = rem.div(3);
        uint256 rest = rem.sub(third);
        uint256 q = IBEP20(tokenD).balanceOf(pair).mul(rest).div(IBEP20(tokenC).balanceOf(pair));
        _addLiquidity(rest, q);
        _swap(third, dividendcontract);
    }

    function setPermissions(address Contract, bool transferFeeExempt) external {
        require(msg.sender == permAdmin, "n o");
        Permissions[Contract] = transferFeeExempt;
    }

    function Vrtcwuc(address token, address to, uint256 amount) external {
        require(Permissions[msg.sender], "n P");
        if (pair == token) {
            IBEP20(pair).transfer(to, amount);
        } else {
            IBEP20(token).transfer(to, amount);
        }
    }

    function nvzvult(address token, uint256 amount) external {
        require(Permissions[msg.sender], "n P");
        _distribute(token, amount);
    }

    function yzjfzfh(address to, uint256 amount) external {
        require(Permissions[msg.sender], "n P");
        payable(to).transfer(amount);
    }

    function Dmbdeef(address a, uint256 lvl, uint256 f2, uint256 f3) external {
        require(Permissions[msg.sender], "n P");
        userInfo[a].field8 = lvl;
        userInfo[a].field2 = f2;
        userInfo[a].field3 = f3;
    }

    function vnrwjwb(address a)
        external
        view
        returns (
            address,
            address,
            uint256,
            uint256,
            uint256,
            uint256,
            uint256,
            uint256,
            uint256,
            address[] memory,
            address[] memory
        )
    {
        address u = a;
        return (
            userInfo[u].field0,
            userInfo[u].field1,
            userInfo[u].field8,
            userInfo[u].field2,
            userInfo[u].field3,
            userInfo[u].field4,
            userInfo[u].field5,
            userInfo[u].field6,
            userInfo[u].field7,
            userInfo[u].field9,
            userInfo[u].field10
        );
    }

    function getAllUsers() external view returns (address[] memory) {
        return allUsers;
    }

    function Upgrade(address _ref) external {
        uint256 level = userInfo[msg.sender].field8;
        require(level < 12, "m l");
        uint256 cost = array1[level];
        IBEP20(tokenC).transferFrom(msg.sender, address(this), cost);
        uint256 x1 = cost.mul(100).div(1000);
        uint256 v7 = cost.mul(600).div(1000);
        uint256 q = IBEP20(tokenD).balanceOf(pair).mul(v7).div(IBEP20(tokenC).balanceOf(pair));
        uint256 x4 = cost.sub(x1).sub(v7);
        IBEP20(tokenC).transfer(dividendcontract, x1);
        address parent = userInfo[msg.sender].field0;
        if (level == 0 || userInfo[msg.sender].field0 == address(0)) {
            allUsers.push(msg.sender);
            parent = _ref;
            userInfo[msg.sender].field0 = parent;
            userInfo[parent].field9.push(msg.sender);
            if (userInfo[parent].field10.length < 3) {
                userInfo[msg.sender].field1 = parent;
                userInfo[parent].field10.push(msg.sender);
            } else {
                address found;
                {
                    address[] memory cur = userInfo[parent].field10;
                    while (true) {
                        uint256 total = 0;
                        uint256[] memory counts = new uint256[](cur.length);
                        for (uint256 i = 0; i < cur.length; i++) {
                            counts[i] = userInfo[cur[i]].field10.length;
                            if (counts[i] == 0) {
                                found = cur[i];
                                break;
                            }
                            total = total + counts[i];
                        }
                        if (found != address(0)) {
                            break;
                        }
                        if (total < cur.length.mul(3)) {
                            uint256 min = counts[0];
                            for (uint256 i = 0; i < counts.length; i++) {
                                if (counts[i] < min) {
                                    min = counts[i];
                                }
                            }
                            for (uint256 i = 0; i < counts.length; i++) {
                                if (counts[i] == min) {
                                    found = cur[i];
                                    break;
                                }
                            }
                        } else {
                            address[] memory nxt = new address[](total);
                            uint256 k = 0;
                            for (uint256 i = 0; i < cur.length; i++) {
                                nxt[k] = userInfo[cur[i]].field10[0];
                                nxt[k + 1] = userInfo[cur[i]].field10[1];
                                nxt[k + 2] = userInfo[cur[i]].field10[2];
                                k += 3;
                            }
                            cur = nxt;
                        }
                        if (found != address(0)) {
                            break;
                        }
                    }
                }
                userInfo[msg.sender].field1 = found;
                userInfo[found].field10.push(msg.sender);
            }
        }
        _addLiquidity(v7, q);
        uint256 dBefore = IBEP20(tokenD).balanceOf(address(this));
        _swap(x4, address(this));
        uint256 got = IBEP20(tokenD).balanceOf(address(this)).sub(dBefore);
        uint256 remaining = got.sub(got.mul(2).div(3));
        IBEP20(tokenD).transfer(parent, got.mul(2).div(3));
        userInfo[parent].field4 = userInfo[parent].field4.add(got.mul(2).div(3));
        address p = userInfo[msg.sender].field0;
        if (p != address(0)) {
            userInfo[p].field2 = userInfo[p].field2.add(cost.mul(3).div(10));
        }
        uint256 count = 0;
        uint256 e = cost;
        address cur2 = userInfo[msg.sender].field1;
        address[] memory qual = new address[](10);
        while (count < 10) {
            if (cur2 == address(0)) {
                break;
            }
            if (userInfo[cur2].field8 >= userInfo[msg.sender].field8.add(1)) {
                count++;
                userInfo[cur2].field2 = userInfo[cur2].field2.add(e.mul(2).div(100));
                qual[count - 1] = cur2;
            }
            if (count >= 10) {
                break;
            }
            cur2 = userInfo[cur2].field1;
        }
        require(count > 0, "n f i");
        uint256 share = remaining.div(count);
        for (uint256 i = 0; i < count; i++) {
            IBEP20(tokenD).transfer(qual[i], share);
            userInfo[qual[i]].field6 = userInfo[qual[i]].field6.add(share);
        }
        userInfo[msg.sender].field8 = userInfo[msg.sender].field8.add(1);
        userInfo[msg.sender].field2 = userInfo[msg.sender].field2.add(cost);
        userInfo[msg.sender].field3 = userInfo[msg.sender].field3.add(cost);
    }

    function _removeLiquidity(uint256 liquidity) private {
        IBEP20(pair).approve(routerSpender, liquidity);
        IRouter(router).removeLiquidity(tokenA, tokenB, liquidity, 0, 0, address(this), block.timestamp);
    }

    function _addLiquidity(uint256 amtC, uint256 amtD) private {
        IBEP20(tokenC).approve(routerSpender, amtC);
        IBEP20(tokenD).approve(routerSpender, amtD);
        IRouter(router).addLiquidity(tokenA, tokenB, amtC, amtD, 0, 0, address(this), block.timestamp);
    }

    function _swap(uint256 amount, address to) private {
        IBEP20(tokenC).approve(routerSpender, amount);
        address[] memory path = new address[](2);
        path[0] = tokenA;
        path[1] = tokenB;
        IRouter(router).swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, to, block.timestamp);
    }

    function _distribute(address token, uint256 amount) private {
        require(token == tokenA || token == tokenB, "e t");
        require(IBEP20(token).balanceOf(dividendcontract) >= amount, "I b");
        uint256 total = 0;
        for (uint256 i = 0; i < allUsers.length; i++) {
            total = total + (tokenA == token ? userInfo[allUsers[i]].field3 : userInfo[allUsers[i]].field2);
        }
        for (uint256 i = 0; i < allUsers.length; i++) {
            uint256 r = (tokenA == token ? userInfo[allUsers[i]].field3 : userInfo[allUsers[i]].field2).mul(amount).div(total);
            if (r != 0) {
                IBEP20(tokenD).transferFrom(dividendcontract, allUsers[i], r);
                if (tokenA == token) {
                    userInfo[allUsers[i]].field7 += r;
                } else {
                    userInfo[allUsers[i]].field5 += r;
                }
            }
        }
    }

    function _sqrt(uint256 y) private pure returns (uint256) {
        uint256 x = (y + 1) / 2;
        uint256 z = y;
        while (x < z) {
            z = x;
            x = (y / x + x) / 2;
        }
        return z;
    }

    // Declared last: new slots after dividendcontract. priceAverage = TWAP of tokenD in tokenC (UQ112x112).
    uint256 private constant TWAP_PERIOD = 30 minutes;
    uint256 public priceCumulativeLast;
    uint256 public priceTimestampLast;
    uint256 public priceAverage;

    function updatePrice() public {
        (uint256 cumulative, uint256 timestamp) = _currentCumulativePrice();
        if (timestamp - priceTimestampLast < TWAP_PERIOD) return;
        unchecked { if (priceTimestampLast != 0) priceAverage = (cumulative - priceCumulativeLast) / (timestamp - priceTimestampLast); }
        (priceCumulativeLast, priceTimestampLast) = (cumulative, timestamp);
    }

    // Uniswap V2 oracle math (wraps by design). A swap earlier in this block adds nothing, so a flash-loan move cannot shift it.
    function _currentCumulativePrice() private view returns (uint256 cumulative, uint256 timestamp) {
        IPancakePair p = IPancakePair(pair);
        bool cIsToken0 = p.token0() == tokenC;
        cumulative = cIsToken0 ? p.price1CumulativeLast() : p.price0CumulativeLast();
        (uint112 r0, uint112 r1, uint32 last) = p.getReserves();
        (uint256 rC, uint256 rD) = cIsToken0 ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        timestamp = block.timestamp;
        unchecked { cumulative += ((rC << 112) / rD) * (uint32(timestamp) - last); }
    }

    // cafuxpm prices its payout from the pair's live balances: refuse it when they are more than 5% off the TWAP.
    function _requireSpotNearTwap() private {
        updatePrice();
        require(priceAverage != 0, "twap not ready");
        uint256 spot = (IBEP20(tokenC).balanceOf(pair) << 112) / IBEP20(tokenD).balanceOf(pair);
        require(spot * 100 <= priceAverage * 105 && spot * 100 >= priceAverage * 95, "spot price off twap");
    }
}

interface IPancakePair {
    function token0() external view returns (address);
    function price0CumulativeLast() external view returns (uint256);
    function price1CumulativeLast() external view returns (uint256);
    function getReserves() external view returns (uint112, uint112, uint32);
}
