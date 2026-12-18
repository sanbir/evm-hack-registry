// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";

// Patch verification for the MulticallWithETH (BSC, July 2025) arbitrary-call drain.
//
// The fix (patch/fix.diff): before aggregate() forwards a call, it reads the call's selector;
// a token pull (transferFrom / safeTransferFrom / safeBatchTransferFrom) must name msg.sender
// as `from`. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/...) compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-07-MulticallWithETH_exp --match-path test/MulticallWithETH_patch.sol -vv

interface IMulticallWithETH {
    struct Call {
        address target;
        bytes callData;
        uint256 value;
        bool allowFailure;
    }

    struct Result {
        bool success;
        bytes returnData;
    }

    function aggregate(Call[] calldata calls) external payable returns (Result[] memory returnData);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function transferFrom(address, address, uint256) external returns (bool);
}

contract MulticallWithETHPatchTest is Test {
    IMulticallWithETH constant MULTICALL = IMulticallWithETH(0x3DA0F00d5c4E544924bC7282E18497C4A4c92046);
    IERC20Min constant USDC = IERC20Min(0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d);
    address constant VICTIM = 0xfb0De204791110Caa5535aeDf4E71dF5bA68A581;
    string constant PATCHED_RUNTIME = "patch/runtime/0x3da0f00d5c4e544924bc7282e18497c4a4c92046.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 55371342);
        vm.label(address(MULTICALL), "MulticallWithETH");
        vm.label(address(USDC), "USDC");
        vm.label(VICTIM, "Victim");
    }

    function _applyPatch() internal {
        vm.etch(address(MULTICALL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pull(address from, address to, uint256 amount) internal pure returns (IMulticallWithETH.Call[] memory calls) {
        calls = new IMulticallWithETH.Call[](1);
        calls[0] = IMulticallWithETH.Call({
            target: address(USDC),
            callData: abi.encodeWithSelector(IERC20Min.transferFrom.selector, from, to, amount),
            value: 0,
            allowFailure: false
        });
    }

    /// Control: on the original code the same single call drains the victim's USDC.
    function test_vulnerable_drainsApprovedUSDC() public {
        uint256 victimBal = USDC.balanceOf(VICTIM);
        MULTICALL.aggregate(_pull(VICTIM, address(this), victimBal));
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC.balanceOf(address(this)), 18);
        assertEq(USDC.balanceOf(address(this)), victimBal, "attacker took the victim's balance");
        assertEq(USDC.balanceOf(VICTIM), 0, "victim drained");
    }

    /// Patched: the same attack reverts and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBal = USDC.balanceOf(VICTIM);
        uint256 allowanceBefore = USDC.allowance(VICTIM, address(MULTICALL));
        IMulticallWithETH.Call[] memory calls = _pull(VICTIM, address(this), victimBal);

        vm.expectRevert(bytes("from is not the caller"));
        MULTICALL.aggregate(calls);

        // allowFailure = true does not bypass the check either.
        calls[0].allowFailure = true;
        vm.expectRevert(bytes("from is not the caller"));
        MULTICALL.aggregate(calls);

        emit log_named_decimal_uint("patched: victim USDC", USDC.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(address(this)), 18);
        assertEq(USDC.balanceOf(VICTIM), victimBal, "victim keeps its USDC");
        assertEq(USDC.balanceOf(address(this)), 0, "attacker gets nothing");
        assertEq(USDC.allowance(VICTIM, address(MULTICALL)), allowanceBefore, "allowance untouched");
    }

    /// Patched: the approver can still batch a pull of its own tokens, and other calls still forward.
    function test_patched_callerCanStillBatchOwnPulls() public {
        _applyPatch();
        address bob = makeAddr("bob");
        uint256 victimBal = USDC.balanceOf(VICTIM);
        uint256 amount = 1_000e18;

        IMulticallWithETH.Call[] memory calls = new IMulticallWithETH.Call[](2);
        calls[0] = _pull(VICTIM, bob, amount)[0];
        calls[1] = IMulticallWithETH.Call({
            target: address(USDC),
            callData: abi.encodeWithSelector(IERC20Min.balanceOf.selector, bob),
            value: 0,
            allowFailure: false
        });

        vm.prank(VICTIM);
        IMulticallWithETH.Result[] memory res = MULTICALL.aggregate(calls);

        assertTrue(res[0].success && abi.decode(res[0].returnData, (bool)), "own pull succeeded");
        assertEq(abi.decode(res[1].returnData, (uint256)), amount, "plain call forwarded");
        assertEq(USDC.balanceOf(bob), amount, "bob received the tokens");
        assertEq(USDC.balanceOf(VICTIM), victimBal - amount, "debited from the caller");
        emit log_named_decimal_uint("patched: own pull moved USDC", USDC.balanceOf(bob), 18);
    }
}
