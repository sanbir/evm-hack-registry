// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {
    ParaSwapDAIApprovalAttack,
    IParaSwapSimpleSwap1352,
    ATTACKER,
    DAI_SOURCE_ACCOUNT,
    BALANCER_VAULT,
    PARASWAP_AUGUSTUS,
    TOKEN_TRANSFER_PROXY,
    WETH_TOKEN,
    DAI_TOKEN,
    DAI_DRAIN_AMOUNT,
    HISTORICAL_DEADLINE
} from "./ParaSwapDAIApproval_exp.sol";

// Patch verification for the ParaSwap Augustus v5 DAI-approval drain (June 2025).
//
// The fix (patch/fix.diff): SimpleSwap.performCalls() already rejects a callee chunk whose
// selector is transferFrom; the patch also rejects DAI's transferFrom aliases
// move(address,address,uint256) (0xbb35783b) and pull(address,uint256) (0xf2d5d56b).
// The patched runtime in patch/runtime/<address>.hex is the patched SimpleSwap source compiled
// with the on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode. AugustusSwapper (0xDEF171...) delegatecalls simpleSwap() into this contract.
//
// Run offline: _shared/run_poc.sh 2025-06-ParaSwapDAIApproval_exp --match-path test/ParaSwapDAIApproval_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
}

interface IDAIPull {
    function pull(address usr, uint256 wad) external;
}

/// Stand-in for a swap adapter/pool: the router first transfers WETH to it (callee 0), then
/// calls swap() (callee 1), which pays DAI out at a fixed rate to the router.
contract MockWethDaiPool {
    uint256 public constant RATE = 2_500; // DAI per WETH

    function swap(uint256 wethIn, address to) external {
        require(IERC20Min(WETH_TOKEN).balanceOf(address(this)) >= wethIn, "WETH not received");
        IERC20Min(DAI_TOKEN).transfer(to, wethIn * RATE);
    }
}

contract ParaSwapDAIApprovalPatchTest is Test {
    address constant SIMPLE_SWAP = 0x66C1c25d7D2bd4A32Ed33501E202B275030f402C;
    string constant PATCHED_RUNTIME = "patch/runtime/0x66c1c25d7d2bd4a32ed33501e202b275030f402c.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 22_778_354);
        vm.roll(22_778_355);
        vm.warp(HISTORICAL_DEADLINE);
        vm.label(SIMPLE_SWAP, "SimpleSwap");
        vm.label(PARASWAP_AUGUSTUS, "ParaSwap Augustus");
        vm.label(DAI_SOURCE_ACCOUNT, "DAI source account");
    }

    /// anvil_state.json holds an account with code 0x00 at this test contract's first CREATE
    /// address (0x5615...), so a plain `new` hits CreateCollision; deploy with CREATE2 instead.
    function _deployAttack() internal returns (ParaSwapDAIApprovalAttack) {
        return new ParaSwapDAIApprovalAttack{salt: bytes32(uint256(0x1352))}(ATTACKER);
    }

    function _applyPatch() internal {
        vm.etch(SIMPLE_SWAP, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched router lets the attack drain the victim's DAI.
    function test_vulnerable_exploitDrainsApprovedDai() public {
        uint256 victimBefore = IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT);
        uint256 attackerBefore = IERC20Min(DAI_TOKEN).balanceOf(ATTACKER);
        ParaSwapDAIApprovalAttack attack = _deployAttack();
        attack.execute();
        uint256 stolen = IERC20Min(DAI_TOKEN).balanceOf(ATTACKER) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker DAI gained", stolen, 18);
        emit log_named_decimal_uint("vulnerable: victim DAI after", IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT), 18);
        assertEq(stolen, DAI_DRAIN_AMOUNT, "attacker receives the victim's DAI");
        assertEq(victimBefore - IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT), DAI_DRAIN_AMOUNT);
    }

    /// The same attack against the patched router reverts; the victim keeps its DAI.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT);
        uint256 attackerBefore = IERC20Min(DAI_TOKEN).balanceOf(ATTACKER);
        uint256 vaultWethBefore = IERC20Min(WETH_TOKEN).balanceOf(BALANCER_VAULT);
        uint256 allowanceBefore = IERC20Min(DAI_TOKEN).allowance(DAI_SOURCE_ACCOUNT, PARASWAP_AUGUSTUS);

        ParaSwapDAIApprovalAttack attack = _deployAttack();
        vm.expectRevert(bytes("move/pull not allowed for externalCall"));
        attack.execute();

        emit log_named_decimal_uint("patched: victim DAI after", IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT), 18);
        emit log_named_decimal_uint("patched: attacker DAI after", IERC20Min(DAI_TOKEN).balanceOf(ATTACKER), 18);
        assertEq(IERC20Min(DAI_TOKEN).balanceOf(DAI_SOURCE_ACCOUNT), victimBefore, "victim keeps its DAI");
        assertEq(IERC20Min(DAI_TOKEN).balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(IERC20Min(WETH_TOKEN).balanceOf(BALANCER_VAULT), vaultWethBefore, "flash loan rolled back");
        // The stale allowance to the router is still there; the patched router just cannot use it.
        assertEq(IERC20Min(DAI_TOKEN).allowance(DAI_SOURCE_ACCOUNT, PARASWAP_AUGUSTUS), allowanceBefore);
        assertGt(allowanceBefore, DAI_DRAIN_AMOUNT);
        emit log_named_uint("victim DAI allowance to the Augustus router", allowanceBefore);
    }

    /// The other DAI alias, pull(), is rejected the same way.
    function test_patched_pullAliasBlocked() public {
        _applyPatch();
        address caller = makeAddr("caller");
        address[] memory callees = new address[](1);
        callees[0] = DAI_TOKEN;
        bytes memory exchangeData = abi.encodeWithSelector(IDAIPull.pull.selector, DAI_SOURCE_ACCOUNT, uint256(1e18));
        uint256[] memory startIndexes = new uint256[](2);
        startIndexes[1] = exchangeData.length;

        IParaSwapSimpleSwap1352.SimpleData memory data =
            _data(WETH_TOKEN, DAI_TOKEN, 0, callees, exchangeData, startIndexes, payable(caller));
        vm.prank(caller, caller); // TokenTransferProxy requires from == tx.origin for EOAs
        vm.expectRevert(bytes("move/pull not allowed for externalCall"));
        IParaSwapSimpleSwap1352(PARASWAP_AUGUSTUS).simpleSwap(data);
    }

    /// An honest swap through the patched router still works: WETH is pulled from the user,
    /// sent to a pool, the pool pays DAI to the router and the router forwards it to the user.
    function test_patched_honestSwapStillWorks() public {
        _applyPatch();
        address user = makeAddr("user");
        MockWethDaiPool pool = new MockWethDaiPool{salt: bytes32(uint256(0x1352))}(); // CREATE2: see _deployAttack()
        uint256 amountIn = 1 ether;
        uint256 expectedOut = amountIn * pool.RATE();
        deal(WETH_TOKEN, user, amountIn);
        deal(DAI_TOKEN, address(pool), expectedOut);

        address[] memory callees = new address[](2);
        callees[0] = WETH_TOKEN;
        callees[1] = address(pool);
        bytes memory c0 = abi.encodeWithSelector(IERC20Min.transfer.selector, address(pool), amountIn);
        bytes memory c1 = abi.encodeWithSelector(MockWethDaiPool.swap.selector, amountIn, PARASWAP_AUGUSTUS);
        uint256[] memory startIndexes = new uint256[](3);
        startIndexes[1] = c0.length;
        startIndexes[2] = c0.length + c1.length;

        IParaSwapSimpleSwap1352.SimpleData memory data =
            _data(WETH_TOKEN, DAI_TOKEN, amountIn, callees, bytes.concat(c0, c1), startIndexes, payable(user));
        data.toAmount = expectedOut;
        data.expectedAmount = expectedOut;

        uint256 daiBefore = IERC20Min(DAI_TOKEN).balanceOf(user);
        vm.startPrank(user, user); // TokenTransferProxy requires from == tx.origin for EOAs
        IERC20Min(WETH_TOKEN).approve(TOKEN_TRANSFER_PROXY, amountIn);
        uint256 received = IParaSwapSimpleSwap1352(PARASWAP_AUGUSTUS).simpleSwap(data);
        vm.stopPrank();

        emit log_named_decimal_uint("honest swap: DAI received", received, 18);
        assertEq(received, expectedOut, "router reports the swap output");
        assertEq(IERC20Min(DAI_TOKEN).balanceOf(user) - daiBefore, expectedOut, "user receives the DAI");
        assertEq(IERC20Min(WETH_TOKEN).balanceOf(user), 0, "user's WETH was spent");
        assertEq(IERC20Min(WETH_TOKEN).balanceOf(address(pool)), amountIn, "pool received the WETH");
    }

    function _data(
        address fromToken,
        address toToken,
        uint256 fromAmount,
        address[] memory callees,
        bytes memory exchangeData,
        uint256[] memory startIndexes,
        address payable beneficiary
    ) internal pure returns (IParaSwapSimpleSwap1352.SimpleData memory) {
        return IParaSwapSimpleSwap1352.SimpleData({
            fromToken: fromToken,
            toToken: toToken,
            fromAmount: fromAmount,
            toAmount: 1,
            expectedAmount: 1,
            callees: callees,
            exchangeData: exchangeData,
            startIndexes: startIndexes,
            values: new uint256[](callees.length),
            beneficiary: beneficiary,
            partner: payable(address(0)),
            feePercent: 0,
            permit: new bytes(0),
            deadline: HISTORICAL_DEADLINE,
            uuid: bytes16(0)
        });
    }
}
