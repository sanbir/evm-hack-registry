// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

/*  StationX — C-02 (Pashov, June 2024)
    Native deposits are forwarded to the DAO. updateProposalAndExecution
    calls the target with no value, so the deposited ETH cannot leave.
    Lines quoted from the StationX security review.
*/

contract Sink {
    uint256 public received;

    function take() external payable {
        received = msg.value; // STORY: zero value
    }
}

contract ERC20DAO {
    address public factoryAddress;

    constructor(address factory_) {
        factoryAddress = factory_;
    }

    receive() external payable {}

    function updateProposalAndExecution(address _contract, bytes memory _data, uint256 _value) external payable {
        // onlyGnosis / nonReentrant omitted so this execution path can run.
        (bool success,) = _contract.call{value: _value}(_data); // FIX: forward the named value so a native deposit can leave the DAO
        require(success);
    }
}

contract Factory {
    address public constant NATIVE_TOKEN_ADDRESS = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    struct DaoDetails {
        address depositTokenAddress;
        bool assetsStoredOnGnosis;
        address gnosisAddress;
    }

    DaoDetails public _daoDetails;
    address public dao;

    constructor(address dao_) {
        dao = dao_;
        _daoDetails.depositTokenAddress = NATIVE_TOKEN_ADDRESS;
    }

    function _buyGovernanceTokenERC20DAO(uint256 _totalAmount) external payable {
        if (_daoDetails.depositTokenAddress == NATIVE_TOKEN_ADDRESS) {
            payable(_daoDetails.assetsStoredOnGnosis ? _daoDetails.gnosisAddress : dao).call{value: _totalAmount}(""); // STORY: deposit
        }
    }
}

contract Exploit {
    ERC20DAO public dao;
    Factory public factory;
    Sink public sink;
    uint256 public stillThere;
    uint256 public forwarded;

    constructor() {
        dao = new ERC20DAO(address(this));
        factory = new Factory(address(dao));
        sink = new Sink();
    }

    function run() external {
        factory._buyGovernanceTokenERC20DAO{value: 1 ether}(1 ether); // STORY: buy
        bytes memory data = abi.encodeWithSelector(Sink.take.selector);
        IERC20DAOVuln(address(dao)).updateProposalAndExecution(address(sink), data); // STORY: execute
        forwarded = sink.received();
        stillThere = address(dao).balance; // STORY: stuck balance
        require(forwarded == 0, "value moved");
        require(stillThere == 1 ether, "not stuck"); // STORY: harm
    }
}

// The pre-fix entry point. The exploit keeps sending the same calldata (same
// selector and arguments) as in the vulnerable run; the patched ERC20DAO no
// longer exposes it.
interface IERC20DAOVuln {
    function updateProposalAndExecution(address _contract, bytes memory _data) external;
}
