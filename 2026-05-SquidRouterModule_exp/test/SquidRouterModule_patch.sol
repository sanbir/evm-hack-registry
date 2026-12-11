// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./SquidRouterModule_exp.sol";

// Patch verification for the SquidRouterModule (May 2026) caller-supplied-delegate drain.
//
// The fix (patch/fix.diff): _processPayload() requires the delegate decoded from the
// payload to equal _getDelegate() (msg.sender, or the delegate whose signed batch the
// DelegateBundler is running), the same subject the same-chain path checks. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/...) compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// The attack is the PoC's own ExploitExecutor (imported from SquidRouterModule_exp.sol),
// etched at the historical attack-contract address exactly as the PoC does.
//
// Run offline: _shared/run_poc.sh 2026-05-SquidRouterModule_exp --match-path test/SquidRouterModule_patch.sol -vv

interface IWETHLike {
    function allowance(address owner, address spender) external view returns (uint256);
}

contract SquidRouterModulePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x1f1d37a3bf840e35c6a860c7c2da71fe555123ca.hex";
    bytes4 constant INVALID_DELEGATE = bytes4(keccak256("InvalidDelegate(address)"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_170_474);
        vm.roll(25_170_475);
        vm.warp(1_779_689_879);

        // CREATE2 with a fixed salt: the snapshot already has code at this test contract's
        // first CREATE address (the original PoC's setUp hits CreateCollision there).
        ExploitExecutor executor = new ExploitExecutor{salt: bytes32("squid-router-module-patch")}();
        vm.etch(ATTACK_CONTRACT, address(executor).code);
        vm.label(SQUID_ROUTER_MODULE, "SquidRouterModule");
        vm.label(VICTIM_SAFE, "Victim Safe");
        vm.label(PERMISSIONED_DELEGATE, "Permissioned Delegate");
    }

    function _applyPatch() internal {
        vm.etch(SQUID_ROUTER_MODULE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    struct Balances {
        uint256 wbtc;
        uint256 wtao;
        uint256 weth;
        uint256 eth;
        uint256 u;
    }

    function _safeBalances() internal view returns (Balances memory b) {
        b.wbtc = IERC20(WBTC).balanceOf(VICTIM_SAFE);
        b.wtao = IERC20(WTAO).balanceOf(VICTIM_SAFE);
        b.weth = IERC20(WETH_TOKEN).balanceOf(VICTIM_SAFE);
        b.eth = VICTIM_SAFE.balance;
        b.u = IERC20(U_TOKEN).balanceOf(VICTIM_SAFE);
    }

    /// Control: the unpatched module lets anyone name the wildcard delegate and sweep the Safe.
    function test_vulnerable_exploitDrainsSafe() public {
        Balances memory before = _safeBalances();
        uint256 poolWbtcBefore = IERC20(WBTC).balanceOf(WBTC_U_POOL);

        vm.prank(ATTACKER, ATTACKER);
        ExploitExecutor(ATTACK_CONTRACT).attack();

        Balances memory afterB = _safeBalances();
        emit log_named_decimal_uint("vulnerable: Safe WBTC before", before.wbtc, 8);
        emit log_named_decimal_uint("vulnerable: Safe WBTC after", afterB.wbtc, 8);
        emit log_named_decimal_uint("vulnerable: Safe u after", afterB.u, 18);
        assertGt(before.wbtc, 0);
        assertEq(afterB.wbtc, 0, "WBTC swept");
        assertEq(afterB.wtao, 0, "wTAO swept");
        assertEq(afterB.weth, 0, "WETH swept");
        assertEq(afterB.eth, 0, "ETH swept");
        assertEq(IERC20(WBTC).balanceOf(WBTC_U_POOL) - poolWbtcBefore, before.wbtc, "pool got the Safe's WBTC");
    }

    /// The patched module: the same attack reverts InvalidDelegate and the Safe keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Balances memory before = _safeBalances();
        uint256 wtaoAllowanceBefore = IERC20(WTAO).allowance(VICTIM_SAFE, PERMIT2);

        vm.expectRevert(abi.encodeWithSelector(INVALID_DELEGATE, PERMISSIONED_DELEGATE));
        vm.prank(ATTACKER, ATTACKER);
        ExploitExecutor(ATTACK_CONTRACT).attack();

        Balances memory afterB = _safeBalances();
        emit log_named_decimal_uint("patched: Safe WBTC after", afterB.wbtc, 8);
        emit log_named_decimal_uint("patched: Safe wTAO after", afterB.wtao, 9);
        emit log_named_decimal_uint("patched: Safe ETH after", afterB.eth, 18);
        assertEq(afterB.wbtc, before.wbtc, "WBTC kept");
        assertEq(afterB.wtao, before.wtao, "wTAO kept");
        assertEq(afterB.weth, before.weth, "WETH kept");
        assertEq(afterB.eth, before.eth, "ETH kept");
        assertEq(afterB.u, before.u, "no u received");
        assertEq(IERC20(WTAO).allowance(VICTIM_SAFE, PERMIT2), wtaoAllowanceBefore, "no new approval");
    }

    /// The patch keeps the express path working for the delegate itself: a payload naming
    /// the caller still runs its actions on the Safe (wrap 0.01 ETH, approve Permit2).
    function test_patched_delegateRunsOwnExpressActions() public {
        _applyPatch();
        Balances memory before = _safeBalances();

        ActionsExecutionParams memory params;
        params.actions = new ExecuteAction[](2);
        params.actions[0] =
            ExecuteAction({actionType: ExecuteActionType.NATIVE_WRAP, encodedData: abi.encode(uint256(0.01 ether))});
        params.actions[1] = ExecuteAction({
            actionType: ExecuteActionType.ERC20_APPROVE, encodedData: abi.encode(WETH_TOKEN, PERMIT2, uint256(1 ether))
        });
        params.isStrict = true;
        bytes memory payload = abi.encode(SQUID_ROUTER_MODULE, VICTIM_SAFE, PERMISSIONED_DELEGATE, params);

        vm.prank(PERMISSIONED_DELEGATE);
        ISquidRouterModule(SQUID_ROUTER_MODULE).expressExecuteWithToken(
            bytes32(uint256(1)), "", SQUID_ROUTER_SOURCE, payload, AXELAR_TOKEN_SYMBOL, 0
        );

        Balances memory afterB = _safeBalances();
        assertEq(afterB.eth, before.eth - 0.01 ether, "ETH wrapped");
        assertEq(afterB.weth, before.weth + 0.01 ether, "WETH credited to the Safe");
        assertEq(IWETHLike(WETH_TOKEN).allowance(VICTIM_SAFE, PERMIT2), 1 ether, "approval set");
    }

    /// The same-chain path (which already bound the delegate to the caller) is unchanged.
    function test_patched_sameChainActionsStillWork() public {
        _applyPatch();
        uint256 ethBefore = VICTIM_SAFE.balance;

        ActionsExecutionParams memory params;
        params.actions = new ExecuteAction[](1);
        params.actions[0] =
            ExecuteAction({actionType: ExecuteActionType.NATIVE_WRAP, encodedData: abi.encode(uint256(0.005 ether))});
        params.isStrict = true;

        vm.prank(PERMISSIONED_DELEGATE);
        ISameChain(SQUID_ROUTER_MODULE).executeSameChainActions(VICTIM_SAFE, params);
        assertEq(VICTIM_SAFE.balance, ethBefore - 0.005 ether, "ETH wrapped via same-chain path");
    }
}

interface ISameChain {
    function executeSameChainActions(address safe, ActionsExecutionParams calldata params) external;
}
