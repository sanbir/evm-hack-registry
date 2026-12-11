// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract FeeToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    // Model: a fee token is an ERC-20, so it can be transferred (the reduction only needed mint).
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract Treasury {
    address public immutable owner = msg.sender; // FIX: the deployer may recover fee tokens
    receive() external payable {}
    function withdraw(address target, uint256 value) external {
        require(value <= address(this).balance, "insufficient");
        (bool ok,) = payable(target).call{value: value}("");
        require(ok, "withdraw failed");
    }
    // FIX: owner-only ERC-20 withdrawal, as Otim's withdrawERC20 (TOB-OTIM-4)
    function withdrawToken(address token, address target, uint256 value) external {
        require(msg.sender == owner, "not owner");
        require(target != address(0), "invalid target");
        require(IERC20Balance(token).balanceOf(address(this)) >= value, "insufficient");
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSignature("transfer(address,uint256)", target, value));
        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "token transfer failed");
    }
}

contract Exploit {
    event Proof(uint256 locked, bool tokenWithdrawalCallSucceeded);
    function run() external {
        Treasury treasury = new Treasury();
        FeeToken token = new FeeToken();
        token.mint(address(treasury), 1000);
        (bool ok,) = address(treasury).call(
            abi.encodeWithSignature("withdrawToken(address,address,uint256)", address(token), msg.sender, 1000)
        );
        emit Proof(token.balanceOf(address(treasury)), ok);
        require(!ok && token.balanceOf(address(treasury)) == 1000, "ERC20 was recoverable");
    }
}

interface IERC20Balance {
    function balanceOf(address account) external view returns (uint256);
}
