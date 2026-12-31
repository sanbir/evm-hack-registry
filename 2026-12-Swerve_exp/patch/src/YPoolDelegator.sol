pragma solidity 0.6.10;
pragma experimental ABIEncoderV2;


contract YPoolDelegator {
    address[] public _coins;
    address[] public _underlying_coins;
    uint256[] public _balances;
    uint256 public A;
    uint256 public fee;
    uint256 public admin_fee;
    uint256 constant max_admin_fee = 5 * 10 ** 9;
    address public owner;
    address token;
    uint256 public admin_actions_deadline;
    uint256 public transfer_ownership_deadline;
    uint256 public future_A;
    uint256 public future_fee;
    uint256 public future_admin_fee;
    address public future_owner;
    
    uint256 kill_deadline;
    uint256 constant kill_deadline_dt = 2 * 30 * 86400;
    bool is_killed;
    
    constructor(address[4] memory _coinsIn, address[4] memory _underlying_coinsIn, address _pool_token, uint256 _A, uint256 _fee) public {
        for (uint i = 0; i < 4; i++) {
            require(_coinsIn[i] != address(0));
            require(_underlying_coinsIn[i] != address(0));
            _balances.push(0);
            _coins.push(_coinsIn[i]);
            _underlying_coins.push(_underlying_coinsIn[i]);
        }
        A = _A;
        fee = _fee;
        admin_fee = 0;
        owner = msg.sender;
        kill_deadline = block.timestamp + kill_deadline_dt;
        is_killed = false;
        token = _pool_token;
    }
    
    function balances(int128 i) public view returns (uint256) {
        return _balances[uint256(i)];
    }
    
    function coins(int128 i) public view returns (address) {
        return _coins[uint256(i)];
    }
    
    function underlying_coins(int128 i) public view returns (address) {
        return _underlying_coins[uint256(i)];
    }

    fallback() external payable {
        address _target = 0xA5407eAE9Ba41422680e2e00537571bcC53efBfD;

        assembly {
            let _calldataMemOffset := mload(0x40)
            let _callDataSZ := calldatasize()
            let _size := and(add(_callDataSZ, 0x1f), not(0x1f))
            mstore(0x40, add(_calldataMemOffset, _size))
            calldatacopy(_calldataMemOffset, 0x0, _callDataSZ)
            let _retval := delegatecall(gas(), _target, _calldataMemOffset, _callDataSZ, 0, 0)
            switch _retval
            case 0 {
                revert(0,0)
            } default {
                let _returndataMemoryOff := mload(0x40)
                mstore(0x40, add(_returndataMemoryOff, returndatasize()))
                returndatacopy(_returndataMemoryOff, 0x0, returndatasize())
                return(_returndataMemoryOff, returndatasize())
            }
        }
    }

    // Fix: a swap may not lower the pool's invariant D. The delegated exchange code stores the
    // bought coin's balance rounded down to a whole token unit; at a dust balance that unit is
    // most of D, and the next add_liquidity is minted LP against the deflated D.
    function exchange(int128, int128, uint256, uint256) external {
        _swapKeepingInvariant();
    }

    function exchange_underlying(int128, int128, uint256, uint256) external {
        _swapKeepingInvariant();
    }

    function _swapKeepingInvariant() internal {
        uint256 priceBefore = _virtualPrice();
        (bool ok, ) = address(0xA5407eAE9Ba41422680e2e00537571bcC53efBfD).delegatecall(msg.data);
        require(ok);
        require(_virtualPrice() >= priceBefore, "swap lowers the invariant");
    }

    // get_virtual_price() = D * 1e18 / LP supply, answered by the delegated pool code
    function _virtualPrice() internal view returns (uint256 price) {
        (bool ok, bytes memory ret) = address(this).staticcall(abi.encodeWithSignature("get_virtual_price()"));
        require(ok && ret.length == 32);
        price = abi.decode(ret, (uint256));
    }
}