// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract PositionManager { mapping(uint256=>uint256) public liquidity; constructor(){liquidity[1]=1000; liquidity[2]=1000; token0[2]=address(this);}
    // FIX (EaseDeFi 8071708): each position records its pool's token0. Position 2 is the vault's own wNXM/stNXM position (stNXM, here
    // address(this), is token0); position 1 is an arbitrary position from another pool. Only positions whose pool holds stNXM can be unwound.
    mapping(uint256=>address) public token0;
    function decreaseLiquidity(uint256 tokenId,uint128 amount) external returns(uint256){ require(token0[tokenId]==address(this),"Dex token ID is not valid."); uint256 l=liquidity[tokenId]; require(l>=amount,"liquidity"); liquidity[tokenId]=l-amount; return amount; } }
contract Exploit { uint256 public stolen; bool public harmed; event Proof(uint256 amount);
    function run() external { PositionManager nfp=new PositionManager();
        // @> decreaseLiquidity(uint256 tokenId, uint128 liquidity) has no check for a valid tokenId/owner
        stolen=nfp.decreaseLiquidity(1,1000); harmed=stolen==1000; emit Proof(stolen); require(harmed,"position owner checked"); }
}
