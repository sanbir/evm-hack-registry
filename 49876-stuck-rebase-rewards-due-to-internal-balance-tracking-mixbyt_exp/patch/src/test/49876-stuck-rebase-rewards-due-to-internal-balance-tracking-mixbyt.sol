// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

/*  Enjoyoors — userSupply stores the raw deposit, so rebase rewards stick
    (MixBytes, AuditVault 49876).
    SYNTHETIC, cheatcode-free. A 100 deposit is tracked as 100. The token
    then rebases 25 onto the vault. withdraw will not pay more than
    userSupply, so 25 stays in the vault forever. Share accounting pays 125. */

contract RebaseToken {
    mapping(address => uint256) public balanceOf;
    address public immutable minter;

    constructor() {
        minter = msg.sender;
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == minter, "minter");
        balanceOf[to] += amount;
    }

    function rebase(address holder, uint256 amount) external {
        balanceOf[holder] += amount;
    }

    function transfer(address to, uint256 amount) external {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}

contract Deposits {
    RebaseToken public token;
    mapping(address => mapping(address => uint256)) public userSupply;
    mapping(address => uint256) public totalSupply;

    constructor(RebaseToken token_) {
        token = token_;
    }

    function deposit(address token_, uint256 amount) external {
        require(token_ == address(token), "token");
        uint256 cash = token.balanceOf(address(this));
        token.transferFrom(msg.sender, address(this), amount);
        // FIX: userSupply and totalSupply hold shares of the vault's balance, so a rebase accrues to holders.
        uint256 shares = totalSupply[token_] == 0 ? amount : amount * totalSupply[token_] / cash;
        require(shares > 0, "zero shares");
        totalSupply[token_] += shares;
        userSupply[token_][msg.sender] += shares;
    }

    function withdraw(address token_, uint256 amount) external returns (uint256) {
        uint256 all = totalSupply[token_];
        uint256 cash = token.balanceOf(address(this));
        // FIX: burn the shares `amount` is worth at the current balance, rounded up in the vault's favour.
        uint256 shares = (amount * all + cash - 1) / cash;
        require(userSupply[token_][msg.sender] >= shares, "supply");
        userSupply[token_][msg.sender] -= shares;
        totalSupply[token_] = all - shares;
        token.transfer(msg.sender, amount);
        return amount;
    }

    function withdrawShares(address token_) external returns (uint256 paid) {
        uint256 shares = userSupply[token_][msg.sender];
        uint256 all = totalSupply[token_];
        uint256 cash = token.balanceOf(address(this));
        paid = all == 0 ? 0 : shares * cash / all;
        userSupply[token_][msg.sender] = 0;
        totalSupply[token_] = all - shares;
        token.transfer(msg.sender, paid);
    }
}

contract Exploit {
    RebaseToken public token;
    Deposits public vault;
    uint256 public got;
    uint256 public stuck;
    uint256 public fair;

    constructor() {
        token = new RebaseToken();
        vault = new Deposits(token);
        token.mint(address(this), 100);
    }

    function run() external {
        vault.deposit(address(token), 100);
        require(vault.userSupply(address(token), address(this)) == 100, "tracked 100");
        token.rebase(address(vault), 25);
        require(token.balanceOf(address(vault)) == 125, "cash is 125");
        got = vault.withdraw(address(token), 100);
        stuck = token.balanceOf(address(vault));
        fair = 125;
        require(got == 100, "only the tracked deposit");
        require(stuck == 25, "rebase stuck");
        require(fair == got + stuck, "shares would pay 125");
        require(vault.userSupply(address(token), address(this)) == 0, "supply cleared");
    }
}
