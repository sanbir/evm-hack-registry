// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {Exploit} from "./2023-12-BEARNDAO.sol";

// Patch verification for the BEARN/Bvaults convertDustToEarned() drain (BSC, Dec 2023).
//
// The fix (patch/fix.diff): convertDustToEarned() gets the contract's existing
// `onlyStrategist` modifier (strategist or operator), so an outsider can no longer make
// the strategy dump its whole BUSD balance with amountOutMin = 0 inside a flash loan.
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/BvaultsStrategy.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's standalone copy of the DeFiHackLabs attack
// (test/2023-12-BEARNDAO.sol : Exploit), so the same contract runs against both versions.
//
// Run: _shared/run_poc.sh 2023-12-BEARNDAO_exp -vv

interface IStrategy {
    function convertDustToEarned() external;
    function operator() external view returns (address);
    function strategist() external view returns (address);
    function paths(address, address, uint256) external view returns (address);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

interface IRouterMin {
    function getAmountsOut(uint256 amountIn, address[] calldata path) external view returns (uint256[] memory);
}

contract BEARNDAOPatchTest is Test {
    address constant STRATEGY = 0x21125d94Cfe886e7179c8D2fE8c1EA8D57C73E0e;
    IERC20Min constant BUSD = IERC20Min(0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56);
    IERC20Min constant ALPACA = IERC20Min(0x8F0528cE5eF7B51152A59745bEfDD91D97091d2F);
    address constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    IRouterMin constant ROUTER = IRouterMin(0x05fF2B0DB69458A0750badebc4f9e13aDd608C7F);

    // Real operator / strategist of the strategy at the fork block (slots 9 and 10;
    // `cast storage ... --block 34099688`). The sparse fork state lacks these slots because
    // the vulnerable run never reads them; the overlay sets the same values.
    address constant OPERATOR = 0x4C4871e1c48Bc7C1e86d9cf3D41846E9A2C24c36;

    string constant PATCHED_RUNTIME = "patch/runtime/0x21125d94cfe886e7179c8d2fe8c1ea8d57c73e0e.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 34_099_688);
        vm.store(STRATEGY, bytes32(uint256(9)), bytes32(uint256(uint160(OPERATOR))));
        vm.store(STRATEGY, bytes32(uint256(10)), bytes32(uint256(uint160(OPERATOR))));
        vm.label(STRATEGY, "BvaultsStrategy");
    }

    function _applyPatch() internal {
        vm.etch(STRATEGY, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployExploit() internal returns (Exploit exploit) {
        exploit = new Exploit();
        // The Playground setup sends 1 BNB to the exploit (deposited to WBNB before repay).
        vm.deal(address(this), 1 ether);
        (bool ok,) = address(exploit).call{value: 1 ether}("");
        require(ok, "fund exploit");
    }

    /// Control: the unpatched strategy dumps its BUSD and the attacker walks away with ~761K BUSD.
    function test_vulnerable_exploitDrainsStrategy() public {
        uint256 strategyBefore = BUSD.balanceOf(STRATEGY);
        Exploit exploit = _deployExploit();
        exploit.exploit();
        uint256 profit = BUSD.balanceOf(address(this));
        emit log_named_decimal_uint("vulnerable: strategy BUSD before", strategyBefore, 18);
        emit log_named_decimal_uint("vulnerable: strategy BUSD after", BUSD.balanceOf(STRATEGY), 18);
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", profit, 18);
        assertEq(BUSD.balanceOf(STRATEGY), 0, "strategy sold all its BUSD");
        assertGt(profit, 760_000 ether, "attacker profits ~761K BUSD");
    }

    /// The patched strategy: the same attack reverts and the strategy keeps every BUSD.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 strategyBefore = BUSD.balanceOf(STRATEGY);
        uint256 alpacaBefore = ALPACA.balanceOf(STRATEGY);
        Exploit exploit = _deployExploit();

        vm.expectRevert(bytes("BvaultsStrategy: caller is not the strategist"));
        exploit.exploit();

        emit log_named_decimal_uint("patched: strategy BUSD before", strategyBefore, 18);
        emit log_named_decimal_uint("patched: strategy BUSD after", BUSD.balanceOf(STRATEGY), 18);
        emit log_named_decimal_uint("patched: attacker BUSD", BUSD.balanceOf(address(this)), 18);
        assertEq(BUSD.balanceOf(STRATEGY), strategyBefore, "strategy keeps its BUSD");
        assertEq(ALPACA.balanceOf(STRATEGY), alpacaBefore, "no swap happened");
        assertEq(BUSD.balanceOf(address(this)), 0, "attacker gets nothing");
        assertEq(BUSD.balanceOf(address(exploit)), 0, "exploit contract gets nothing");
    }

    /// An outsider calling the function directly (no flash loan) is rejected too.
    function test_patched_outsiderCannotConvertDust() public {
        _applyPatch();
        address outsider = makeAddr("outsider");
        vm.prank(outsider);
        vm.expectRevert(bytes("BvaultsStrategy: caller is not the strategist"));
        IStrategy(STRATEGY).convertDustToEarned();
    }

    /// The patch keeps the maintenance routine working for the strategy's operator: it swaps
    /// the whole want balance along paths[BUSD][ALPACA] and receives exactly the router's quote.
    function test_patched_operatorCanStillConvertDust() public {
        _applyPatch();
        assertEq(IStrategy(STRATEGY).operator(), OPERATOR);
        assertEq(IStrategy(STRATEGY).strategist(), OPERATOR);

        uint256 wantAmt = BUSD.balanceOf(STRATEGY);
        address[] memory path = new address[](3);
        path[0] = IStrategy(STRATEGY).paths(address(BUSD), address(ALPACA), 0);
        path[1] = IStrategy(STRATEGY).paths(address(BUSD), address(ALPACA), 1);
        path[2] = IStrategy(STRATEGY).paths(address(BUSD), address(ALPACA), 2);
        assertEq(path[0], address(BUSD));
        assertEq(path[1], WBNB);
        assertEq(path[2], address(ALPACA));
        uint256[] memory quote = ROUTER.getAmountsOut(wantAmt, path);
        uint256 alpacaBefore = ALPACA.balanceOf(STRATEGY);

        vm.prank(OPERATOR);
        IStrategy(STRATEGY).convertDustToEarned();

        uint256 received = ALPACA.balanceOf(STRATEGY) - alpacaBefore;
        emit log_named_decimal_uint("operator: BUSD converted", wantAmt, 18);
        emit log_named_decimal_uint("operator: ALPACA received", received, 18);
        assertEq(BUSD.balanceOf(STRATEGY), 0, "all want converted");
        assertEq(received, quote[2], "received the unmanipulated router quote");
    }
}
