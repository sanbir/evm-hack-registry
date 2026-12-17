// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/*  Hyperhyper — option collateral is locked with no unlock when payoff is 0
    (Pashov, Hyperhyper 2025-03-30, C-01). SYNTHETIC, cheatcode-free.
    _lockLiquidity and isPayoffAvailable are the blamed lines (@> VULN).

    A call locks `sizeUa` of the underlying. The only release path is
    exerciseOrLiquidatePosition, and that runs only when isPayoffAvailable:
    payoff > 0 and timestamp inside [maturity, maturity + window].
    A worthless option (payoff 0) fails that check inside the window, and
    this contract has no other withdraw. The locked tokens stay in the pool. */

contract Asset {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] = balanceOf[to] + amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        allowance[from][msg.sender] = allowance[from][msg.sender] - amount;
        balanceOf[from] = balanceOf[from] - amount;
        balanceOf[to] = balanceOf[to] + amount;
    }

    function transfer(address to, uint256 amount) external {
        balanceOf[msg.sender] = balanceOf[msg.sender] - amount;
        balanceOf[to] = balanceOf[to] + amount;
    }
}

contract Pool {
    uint8 public constant CALL = 1;
    uint8 public constant PUT = 2;
    uint256 public constant maturity = 1;
    uint256 public constant exerciseWindow = 7 days;

    Asset public token;
    uint256 public lockedToken;
    uint256 public lockedUsd;
    mapping(address => uint256) public lockedTokenOf; // FIX: call collateral locked per writer (appended)

    constructor(Asset _token) {
        token = _token;
    }

    function openCall(uint256 sizeUa) external {
        token.transferFrom(msg.sender, address(this), sizeUa);
        lockedTokenOf[msg.sender] = lockedTokenOf[msg.sender] + sizeUa; // FIX: record whose collateral it is
        _lockLiquidity(CALL, sizeUa);
    }

    function _lockLiquidity(uint8 opType, uint256 size) internal {
        if (opType == CALL) {
            // FIX: this lock is now paired with _unlockLiquidity (exercise or settle).
            lockedToken = lockedToken + size;
        } else if (opType == PUT) {
            lockedUsd = lockedUsd + size;
        }
    }

    /// @dev Payoff is available only for a profitable option inside the window.
    function isPayoffAvailable(uint256 payoff) public view returns (bool) {
        bool inWindow = block.timestamp >= maturity && block.timestamp <= maturity + exerciseWindow;
        bool profitable = payoff > 0;
        return inWindow && profitable;
    }

    function exerciseOrLiquidate(uint256 payoff) external returns (uint256 released) {
        if (!isPayoffAvailable(payoff)) {
            // FIX: an option that is worthless at maturity, or past its window, is settled:
            // its collateral is unlocked and returned to the writer instead of staying locked.
            if (block.timestamp < maturity) return 0;
            uint256 back = lockedTokenOf[msg.sender];
            lockedTokenOf[msg.sender] = 0;
            _unlockLiquidity(CALL, back);
            token.transfer(msg.sender, back);
            return back;
        }
        // FIX: exercise releases only this writer's collateral, the same way settle does.
        uint256 out = lockedTokenOf[msg.sender];
        lockedTokenOf[msg.sender] = 0;
        _unlockLiquidity(CALL, out);
        token.transfer(msg.sender, out);
        return out;
    }

    /// FIX: the unlock that _lockLiquidity was missing.
    function _unlockLiquidity(uint8 opType, uint256 size) internal {
        if (opType == CALL) {
            lockedToken = lockedToken - size;
        } else if (opType == PUT) {
            lockedUsd = lockedUsd - size;
        }
    }
}

contract Exploit {
    uint256 public constant N = 1000 ether;

    Asset public token; // nonce 1
    Pool public pool; // nonce 2
    uint256 public locked;
    bool public exercisable;
    uint256 public released;
    uint256 public stuck;

    constructor() {
        token = new Asset();
        pool = new Pool(token);
    }

    function run() external {
        token.mint(address(this), N);
        token.approve(address(pool), N);
        pool.openCall(N);
        locked = pool.lockedToken();
        exercisable = pool.isPayoffAvailable(0);
        released = pool.exerciseOrLiquidate(0);
        stuck = token.balanceOf(address(pool));
        require(locked == N, "not locked");
        require(exercisable == false, "worthless option looked exercisable");
        if (released != 0) revert("withdraw succeeded");
        require(stuck == N, "locked tokens left the pool");
        require(token.balanceOf(address(this)) == 0, "depositor got the tokens back");
    }
}
