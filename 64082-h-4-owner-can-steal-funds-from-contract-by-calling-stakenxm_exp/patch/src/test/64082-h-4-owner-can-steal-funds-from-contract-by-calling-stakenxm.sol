// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IStakingPool { function depositTo(uint256 amount) external returns(uint256); function withdraw(uint256 id) external returns(uint256); }
contract FakePool is IStakingPool { function depositTo(uint256) external pure returns(uint256){return 7;} function withdraw(uint256) external pure returns(uint256){return 1000;} }
contract StNXM { uint256 public wrapped=1000; address public pool; address public constant STAKING_POOL=0x5A44002A5CE1c2501759387895A3b4818C3F50b3; constructor(){ pool=STAKING_POOL; } function stakeNxm(uint256 amount) external { wrapped-=amount; IStakingPool(pool).depositTo(amount); } function getRewards() external returns(uint256){uint256 r=IStakingPool(pool).withdraw(7); wrapped+=r; return r;} }
contract Exploit { uint256 public reward; bool public harmed; event Proof(uint256 reward);
    function run() external { StNXM staker=new StNXM(); FakePool fake=new FakePool();
        // FIX: stakeNxm no longer takes a pool address; StNXM stakes only into the pool fixed at initialization
        IStNXMV1(address(staker)).stakeNxm(100,address(fake)); reward=staker.getRewards(); harmed=reward==1000; emit Proof(reward); require(harmed,"pool validated"); }
}

// The pre-fix entry point. The attacker keeps sending the same calldata (same selector and
// arguments) as in the vulnerable run; the patched StNXM no longer takes a pool address.
interface IStNXMV1 { function stakeNxm(uint256 amount,address poolAddress) external; }
