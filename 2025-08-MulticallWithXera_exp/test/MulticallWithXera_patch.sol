// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";

// Patch verification for the LUXERA (XERA) dangling-approval drain through Multicall3 (BSC, August 2025).
//
// The fix (patch/fix.diff): before Multicall3 forwards a call (aggregate, tryAggregate, aggregate3,
// aggregate3Value), it reads the call's selector; a token pull (transferFrom / safeTransferFrom /
// safeBatchTransferFrom) must name msg.sender as `from`. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/Multicall3.sol) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2025-08-MulticallWithXera_exp -vv

interface IMulticall3 {
    struct Call3 {
        address target;
        bool allowFailure;
        bytes callData;
    }

    struct Result {
        bool success;
        bytes returnData;
    }

    function aggregate3(Call3[] calldata calls) external payable returns (Result[] memory returnData);
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface IPairMin {
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function getReserves() external view returns (uint112, uint112, uint32);
}

interface IWBNBMin {
    function withdraw(uint256) external;
}

interface IWBNBFull {
    function deposit() external payable;
    function approve(address, uint256) external returns (bool);
}

contract MulticallWithXeraPatchTest is Test {
    IMulticall3 constant MULTICALL3 = IMulticall3(0xcA11bde05977b3631167028862bE2a173976CA11);
    address constant CAKE_LP = 0x231075E4AA60d28681a2d6D4989F8F739BAC15a0;
    IERC20Min constant XERA = IERC20Min(0x93E99aE6692b07A36E7693f4ae684c266633b67d);
    address constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address constant VICTIM = 0x9a619Ae8995A220E8f3A1Df7478A5c8d2afFc542;
    uint256 constant STOLEN = 27_900_000e18;
    uint256 constant WBNB_OUT = 41034748173552867045;
    string constant PATCHED_RUNTIME = "patch/runtime/0xca11bde05977b3631167028862be2a173976ca11.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 58269338 - 1);
        vm.label(address(MULTICALL3), "Multicall3");
        vm.label(address(XERA), "XERA");
        vm.label(CAKE_LP, "XERA/WBNB pair");
        vm.label(VICTIM, "Victim");
    }

    function _applyPatch() internal {
        vm.etch(address(MULTICALL3), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pull(address from, address to, uint256 amount, bool allowFailure)
        internal
        pure
        returns (IMulticall3.Call3[] memory calls)
    {
        calls = new IMulticall3.Call3[](1);
        calls[0] = IMulticall3.Call3({
            target: address(XERA),
            allowFailure: allowFailure,
            callData: abi.encodeWithSelector(IERC20Min.transferFrom.selector, from, to, amount)
        });
    }

    /// Control: on the original code the PoC's three calls turn the victim's XERA into 41.0347 BNB.
    function test_vulnerable_drainsPoolViaApprovedMulticall() public {
        uint256 bnbBefore = address(this).balance;
        MULTICALL3.aggregate3(_pull(VICTIM, CAKE_LP, STOLEN, false));
        IPairMin(CAKE_LP).swap(0, WBNB_OUT, address(this), "");
        IWBNBMin(WBNB).withdraw(WBNB_OUT);

        emit log_named_decimal_uint("vulnerable: attacker BNB profit", address(this).balance - bnbBefore, 18);
        emit log_named_decimal_uint("vulnerable: victim XERA left", XERA.balanceOf(VICTIM), 18);
        assertEq(address(this).balance - bnbBefore, WBNB_OUT, "attacker gained 41.0347 BNB");
        assertEq(XERA.balanceOf(VICTIM), 0, "victim's 27.9M XERA taken");
    }

    /// Patched: the same attack reverts at aggregate3; the victim and the pool keep everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimXera = XERA.balanceOf(VICTIM);
        uint256 allowanceBefore = XERA.allowance(VICTIM, address(MULTICALL3));
        (uint112 r0Before, uint112 r1Before,) = IPairMin(CAKE_LP).getReserves();
        uint256 bnbBefore = address(this).balance;
        assertEq(victimXera, STOLEN, "victim holds 27.9M XERA at the fork block");

        IMulticall3.Call3[] memory calls = _pull(VICTIM, CAKE_LP, STOLEN, false);
        vm.expectRevert(bytes("from is not the caller"));
        MULTICALL3.aggregate3(calls);

        // allowFailure = true does not bypass the check either.
        calls[0].allowFailure = true;
        vm.expectRevert(bytes("from is not the caller"));
        MULTICALL3.aggregate3(calls);

        // With no XERA dumped into the pair, the follow-up swap has nothing to skim.
        vm.expectRevert();
        IPairMin(CAKE_LP).swap(0, WBNB_OUT, address(this), "");

        (uint112 r0After, uint112 r1After,) = IPairMin(CAKE_LP).getReserves();
        emit log_named_decimal_uint("patched: victim XERA", XERA.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: pair WBNB reserve", r1After, 18);
        emit log_named_decimal_uint("patched: attacker BNB profit", address(this).balance - bnbBefore, 18);
        assertEq(XERA.balanceOf(VICTIM), victimXera, "victim keeps its XERA");
        assertEq(r0After, r0Before, "pair XERA reserve unchanged");
        assertEq(r1After, r1Before, "pair WBNB reserve unchanged");
        assertEq(address(this).balance, bnbBefore, "attacker gets nothing");
        assertEq(XERA.allowance(VICTIM, address(MULTICALL3)), allowanceBefore, "allowance untouched");
    }

    /// Patched: a wallet that approved Multicall3 can still batch a pull of its own tokens, and plain
    /// calls still forward. (WBNB is used here: a XERA transfer to a fresh holder enters the XERA
    /// dividend tracker's insert path, whose helper contract is not in the PoC's sparse fork snapshot.)
    function test_patched_callerCanStillBatchOwnPulls() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 amount = 1 ether;
        vm.deal(alice, 2 ether);
        vm.startPrank(alice);
        IWBNBFull(WBNB).deposit{value: 2 ether}();
        IWBNBFull(WBNB).approve(address(MULTICALL3), type(uint256).max);

        IMulticall3.Call3[] memory calls = new IMulticall3.Call3[](2);
        calls[0] = IMulticall3.Call3({
            target: WBNB,
            allowFailure: false,
            callData: abi.encodeWithSelector(IERC20Min.transferFrom.selector, alice, bob, amount)
        });
        calls[1] = IMulticall3.Call3({
            target: WBNB,
            allowFailure: false,
            callData: abi.encodeWithSelector(IERC20Min.balanceOf.selector, bob)
        });
        IMulticall3.Result[] memory res = MULTICALL3.aggregate3(calls);
        vm.stopPrank();

        assertTrue(res[0].success && abi.decode(res[0].returnData, (bool)), "own pull succeeded");
        assertEq(abi.decode(res[1].returnData, (uint256)), amount, "plain call forwarded");
        assertEq(IERC20Min(WBNB).balanceOf(bob), amount, "bob received the tokens");
        assertEq(IERC20Min(WBNB).balanceOf(alice), 1 ether, "debited from the caller");
        emit log_named_decimal_uint("patched: alice's own pull moved WBNB", IERC20Min(WBNB).balanceOf(bob), 18);

        // Alice's standing approval to Multicall3 is no longer public: a third party cannot spend it.
        calls[0].callData = abi.encodeWithSelector(IERC20Min.transferFrom.selector, alice, address(this), amount);
        vm.expectRevert(bytes("from is not the caller"));
        MULTICALL3.aggregate3(calls);
        assertEq(IERC20Min(WBNB).balanceOf(alice), 1 ether, "alice keeps the rest");
    }

    receive() external payable {}
}
