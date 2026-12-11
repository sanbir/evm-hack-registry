// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IOracleTarget { function drain() external; }
contract OracleLess { uint256 public funds=1000;
    // FIX (Oku b449d79): only whitelisted swap targets may be called; the deployer (protocol) curates the list.
    address public immutable targetSetter=msg.sender; mapping(address=>bool) public safeTargets;
    function whitelistTargets(address[] calldata targets) external { require(msg.sender==targetSetter,"!Allowed to set targets"); for(uint256 i=0;i<targets.length;i++){ safeTargets[targets[i]]=!safeTargets[targets[i]]; } }
    function validateTarget(address target) public view { require(safeTargets[target],"Target !Valid"); }
    function fill(address target) external { validateTarget(target); (bool ok,)=target.call(abi.encodeWithSelector(IOracleTarget.drain.selector)); require(ok,"target"); } function payout(address) external { funds=0; } }
contract MaliciousTarget { OracleLess public vault; constructor(OracleLess v){vault=v;} function drain() external { vault.payout(msg.sender); } }
contract Exploit { OracleLess public vault; bool public harmed; event Proof(uint256 remaining);
    function run() external { vault=new OracleLess(); MaliciousTarget target=new MaliciousTarget(vault);
        // @> (uint256 amountOut,) = execute(target, txData, order); with attacker-controlled target/txData
        vault.fill(address(target)); harmed=vault.funds()==0; emit Proof(vault.funds()); require(harmed,"target restricted"); }
}
