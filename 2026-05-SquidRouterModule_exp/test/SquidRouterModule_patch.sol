// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./SquidRouterModule_exp.sol";

// Patch verification for the SquidRouterModule (May 2026) caller-supplied-delegate drain.
//
// The fix (patch/fix.diff): _processPayload() still sends the bridged tokens to the Safe, but
// runs the payload's actions only when the payload's `delegate` is the caller (_getDelegate():
// msg.sender, or the delegate whose signed batch the DelegateBundler is running), the same
// subject the same-chain path uses. Nothing authenticates the payload's delegate on a relayed
// delivery (Squid's bridgeCall relays any sender's payload; the express entry takes it from its
// caller), so a relayed delivery only hands the bridged tokens to the Safe.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// The attack is the PoC's own ExploitExecutor (imported from SquidRouterModule_exp.sol),
// etched at the historical attack-contract address exactly as the PoC does.
//
// Run offline: _shared/run_poc.sh 2026-05-SquidRouterModule_exp --match-path test/SquidRouterModule_patch.sol -vv

interface IAxelarGatewayLike {
    function tokenAddresses(string memory symbol) external view returns (address);
    function validateContractCallAndMint(
        bytes32 commandId,
        string calldata sourceChain,
        string calldata sourceAddress,
        bytes32 payloadHash,
        string calldata symbol,
        uint256 amount
    ) external returns (bool);
}

interface ISquidRouterModuleFull {
    function gateway() external view returns (address);
    function executeWithToken(
        bytes32 commandId,
        string calldata sourceChain,
        string calldata sourceAddress,
        bytes calldata payload,
        string calldata tokenSymbol,
        uint256 amount
    ) external;
    function executeSameChainActions(address safe, ActionsExecutionParams calldata params) external;
}

contract SquidRouterModulePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x1f1d37a3bf840e35c6a860c7c2da71fe555123ca.hex";
    string constant SOURCE_CHAIN = "arbitrum";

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

    // ---- helpers for honest bridge deliveries -----------------------------------------

    /// What _squidRouterBridgeTokens() (L108) on the source chain encodes for the destination:
    /// (module, safe, delegate, destinationChainActionParams), delegate = the source-chain caller.
    function _bridgePayload(uint256 wrapAmount, uint256 approveAmount) internal pure returns (bytes memory) {
        ActionsExecutionParams memory params;
        params.actions = new ExecuteAction[](2);
        params.actions[0] =
            ExecuteAction({actionType: ExecuteActionType.NATIVE_WRAP, encodedData: abi.encode(wrapAmount)});
        params.actions[1] = ExecuteAction({
            actionType: ExecuteActionType.ERC20_APPROVE, encodedData: abi.encode(WETH_TOKEN, PERMIT2, approveAmount)
        });
        params.isStrict = true;
        return abi.encode(SQUID_ROUTER_MODULE, VICTIM_SAFE, PERMISSIONED_DELEGATE, params);
    }

    function _bridgedToken() internal view returns (address) {
        return IAxelarGatewayLike(ISquidRouterModuleFull(SQUID_ROUTER_MODULE).gateway()).tokenAddresses(
            AXELAR_TOKEN_SYMBOL
        );
    }

    /// Express relay: `executor` fronts `amount` of the bridged token and delivers the payload.
    function _express(address executor, bytes32 commandId, bytes memory payload, uint256 amount) internal {
        address token = _bridgedToken();
        deal(token, executor, amount);
        vm.startPrank(executor);
        IERC20(token).approve(SQUID_ROUTER_MODULE, amount);
        ISquidRouterModule(SQUID_ROUTER_MODULE).expressExecuteWithToken(
            commandId, SOURCE_CHAIN, SQUID_ROUTER_SOURCE, payload, AXELAR_TOKEN_SYMBOL, amount
        );
        vm.stopPrank();
    }

    /// Gateway relay: the Axelar gateway approves the message and mints the bridged tokens to the
    /// module (modelled with mockCall + deal; the fork snapshot has no approved command), then any
    /// relayer calls executeWithToken.
    function _gatewayDeliver(address relayer, bytes32 commandId, bytes memory payload, uint256 amount) internal {
        address gw = ISquidRouterModuleFull(SQUID_ROUTER_MODULE).gateway();
        address token = _bridgedToken();
        vm.mockCall(
            gw,
            abi.encodeCall(
                IAxelarGatewayLike.validateContractCallAndMint,
                (commandId, SOURCE_CHAIN, SQUID_ROUTER_SOURCE, keccak256(payload), AXELAR_TOKEN_SYMBOL, amount)
            ),
            abi.encode(true)
        );
        deal(token, SQUID_ROUTER_MODULE, IERC20(token).balanceOf(SQUID_ROUTER_MODULE) + amount);
        vm.prank(relayer);
        ISquidRouterModuleFull(SQUID_ROUTER_MODULE).executeWithToken(
            commandId, SOURCE_CHAIN, SQUID_ROUTER_SOURCE, payload, AXELAR_TOKEN_SYMBOL, amount
        );
    }

    // ---- control -------------------------------------------------------------------------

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

    // ---- patched -------------------------------------------------------------------------

    /// The same attack on the patched module: the three express calls complete, but each one only
    /// "delivers" 0 WETH to the Safe; none of the approve/swap actions runs. The Safe keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        Balances memory before = _safeBalances();
        uint256 poolWbtcBefore = IERC20(WBTC).balanceOf(WBTC_U_POOL);
        uint256 wbtcAllowanceBefore = IERC20(WBTC).allowance(VICTIM_SAFE, PERMIT2);
        uint256 wtaoAllowanceBefore = IERC20(WTAO).allowance(VICTIM_SAFE, PERMIT2);

        vm.prank(ATTACKER, ATTACKER);
        ExploitExecutor(ATTACK_CONTRACT).attack();

        Balances memory afterB = _safeBalances();
        emit log_named_decimal_uint("patched: Safe WBTC after", afterB.wbtc, 8);
        emit log_named_decimal_uint("patched: Safe wTAO after", afterB.wtao, 9);
        emit log_named_decimal_uint("patched: Safe ETH after", afterB.eth, 18);
        assertGt(before.wbtc, 0);
        assertEq(afterB.wbtc, before.wbtc, "WBTC kept");
        assertEq(afterB.wtao, before.wtao, "wTAO kept");
        assertEq(afterB.weth, before.weth, "WETH kept");
        assertEq(afterB.eth, before.eth, "ETH kept");
        assertEq(afterB.u, before.u, "no u received");
        assertEq(IERC20(WBTC).balanceOf(WBTC_U_POOL), poolWbtcBefore, "pool got no WBTC");
        assertEq(IERC20(WBTC).allowance(VICTIM_SAFE, PERMIT2), wbtcAllowanceBefore, "no new WBTC approval");
        assertEq(IERC20(WTAO).allowance(VICTIM_SAFE, PERMIT2), wtaoAllowanceBefore, "no new wTAO approval");
    }

    /// Honest bridge delivered by a third-party express relayer (the payload names the source-chain
    /// delegate, as _squidRouterBridgeTokens builds it): the bridged WETH reaches the Safe and the
    /// call does not revert; the payload's actions are not run. When the gateway-validated message
    /// arrives, the relayer is repaid.
    function test_patched_expressRelayerDeliversBridgedTokens() public {
        _applyPatch();
        address relayer = makeAddr("expressRelayer");
        bytes memory payload = _bridgePayload(0.01 ether, 1 ether);
        Balances memory before = _safeBalances();

        _express(relayer, bytes32(uint256(0xA1)), payload, 0.5 ether);

        Balances memory afterB = _safeBalances();
        assertEq(afterB.weth, before.weth + 0.5 ether, "bridged WETH reached the Safe");
        assertEq(afterB.eth, before.eth, "unauthenticated wrap action not run");
        assertEq(IERC20(WETH_TOKEN).allowance(VICTIM_SAFE, PERMIT2), 0, "unauthenticated approve not run");

        _gatewayDeliver(makeAddr("axelarRelayer"), bytes32(uint256(0xA1)), payload, 0.5 ether);
        assertEq(IERC20(_bridgedToken()).balanceOf(relayer), 0.5 ether, "express relayer repaid");
        assertEq(_safeBalances().weth, before.weth + 0.5 ether, "no double delivery");
    }

    /// Honest bridge delivered on the standard gateway path (no express): the Axelar relayer calls
    /// executeWithToken, the bridged WETH reaches the Safe, nothing reverts, the actions are not run.
    function test_patched_gatewayRelayerDeliversBridgedTokens() public {
        _applyPatch();
        Balances memory before = _safeBalances();

        _gatewayDeliver(makeAddr("axelarRelayer"), bytes32(uint256(0xB2)), _bridgePayload(0.01 ether, 1 ether), 0.3 ether);

        Balances memory afterB = _safeBalances();
        assertEq(afterB.weth, before.weth + 0.3 ether, "bridged WETH reached the Safe");
        assertEq(afterB.eth, before.eth, "unauthenticated wrap action not run");
        assertEq(IERC20(WETH_TOKEN).allowance(VICTIM_SAFE, PERMIT2), 0, "unauthenticated approve not run");
    }

    /// The delegate can still have its destination actions run in the same call by acting as the
    /// express executor itself: then the payload's delegate IS the caller, so the actions run with
    /// its own permissions. The gateway message later repays it and does not re-run anything.
    function test_patched_delegateExpressRunsOwnActions() public {
        _applyPatch();
        bytes memory payload = _bridgePayload(0.01 ether, 1 ether);
        Balances memory before = _safeBalances();
        uint256 delegateTokenBefore = IERC20(_bridgedToken()).balanceOf(PERMISSIONED_DELEGATE);

        _express(PERMISSIONED_DELEGATE, bytes32(uint256(0xC3)), payload, 0.5 ether);

        Balances memory afterB = _safeBalances();
        assertEq(afterB.eth, before.eth - 0.01 ether, "ETH wrapped");
        assertEq(afterB.weth, before.weth + 0.5 ether + 0.01 ether, "bridged + wrapped WETH on the Safe");
        assertEq(IERC20(WETH_TOKEN).allowance(VICTIM_SAFE, PERMIT2), 1 ether, "approval set");

        _gatewayDeliver(makeAddr("axelarRelayer"), bytes32(uint256(0xC3)), payload, 0.5 ether);
        assertEq(
            IERC20(_bridgedToken()).balanceOf(PERMISSIONED_DELEGATE), delegateTokenBefore + 0.5 ether, "delegate repaid"
        );
        assertEq(VICTIM_SAFE.balance, afterB.eth, "actions not re-run");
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
        ISquidRouterModuleFull(SQUID_ROUTER_MODULE).executeSameChainActions(VICTIM_SAFE, params);
        assertEq(VICTIM_SAFE.balance, ethBefore - 0.005 ether, "ETH wrapped via same-chain path");
    }
}
