// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {FiberRouterDrain} from "./2023-11-FiberRouter.sol";

// Patch verification for the FiberRouter (Nov 2023) arbitrary-call approval drain.
//
// The fix (patch/fix.diff): every aggregator call in FiberRouter goes through
// _callAllowListedRouter(), which requires the owner to have allow-listed the exact
// router + function selector pair (Ferrum's routerAllowList design). The patched runtime
// in patch/runtime/<address>.hex is the patched source (patch/src/FiberRouter.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2023-11-FiberRouter_exp --match-path test/FiberRouter_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IFiberRouterPatched {
    function owner() external view returns (address);
    function addRouterAndSelectors(address router, bytes4[] memory selectors) external;
    function isAllowListed(address router, bytes memory selector) external view returns (bool);
    function swapAndCrossOneInch(
        address swapRouter,
        uint256 amountIn,
        uint256 amountCrossMin,
        uint256 crossTargetNetwork,
        address crossTargetToken,
        address crossTargetAddress,
        uint256 swapBridgeAmount,
        bytes memory _calldata,
        address fromToken,
        address foundryToken
    ) external;
}

interface IPancakeRouterLike {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);
}

contract FiberRouterPatchTest is Test {
    IFiberRouterPatched constant FIBER = IFiberRouterPatched(0x4826e896E39DC96A8504588D21e9D44750435e2D);
    IERC20Like constant USDC = IERC20Like(0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d);
    IERC20Like constant WBNB = IERC20Like(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    address constant POOL = 0x6697fA48f7335F4D59655aA4910F517ec4109987; // FundManager
    address constant PANCAKE_ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address constant VICTIM = 0x4da35bf35504D77e5C5E9Db6a35B76eB4479306a;
    address constant CROSS_TOKEN = 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E;
    // Ownable._owner (slot 1) at block 33,874,498, read with
    // `cast storage 0x4826e896E39DC96A8504588D21e9D44750435e2D 1 --block 33874498` on a BSC
    // archive RPC. The sparse anvil dump does not hold it (the PoC never reads it).
    address constant REAL_OWNER = 0x4da35bf35504D77e5C5E9Db6a35B76eB4479306a;

    string constant PATCHED_RUNTIME = "patch/runtime/0x4826e896e39dc96a8504588d21e9d44750435e2d.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 33_874_498);
        vm.label(address(FIBER), "FiberRouter");
        vm.label(address(USDC), "USDC");
        vm.label(POOL, "FundManager");
        vm.label(VICTIM, "Victim");
    }

    function _applyPatch() internal {
        vm.etch(address(FIBER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The Playground's attack (test/2023-11-FiberRouter.sol, a cheatcode-free copy of
    /// the DeFiHackLabs inline attack): same calls, same parameters.
    function _deployAttacker() internal returns (FiberRouterDrain attacker) {
        attacker = new FiberRouterDrain{salt: bytes32(uint256(0xF1BE4))}();
        vm.deal(address(attacker), 0.001 ether);
    }

    /// Control: the unpatched router lets anyone spend the victim's USDC approval.
    function test_vulnerable_drainsVictimApproval() public {
        uint256 victimBefore = USDC.balanceOf(VICTIM);
        FiberRouterDrain attacker = _deployAttacker();
        attacker.attack();
        emit log_named_decimal_uint("vulnerable: victim USDC before", victimBefore, 18);
        emit log_named_decimal_uint("vulnerable: victim USDC after", USDC.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC.balanceOf(address(attacker)), 18);
        assertEq(USDC.balanceOf(VICTIM), 0, "victim drained");
        assertEq(USDC.balanceOf(address(attacker)), victimBefore, "attacker took the whole balance");
    }

    /// The patched router: the same attack reverts and the victim keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = USDC.balanceOf(VICTIM);
        uint256 allowanceBefore = USDC.allowance(VICTIM, address(FIBER));
        FiberRouterDrain attacker = _deployAttacker();

        vm.expectRevert(bytes("FR: Router and selector not whitelisted"));
        attacker.attack();

        emit log_named_decimal_uint("patched: victim USDC before", victimBefore, 18);
        emit log_named_decimal_uint("patched: victim USDC after", USDC.balanceOf(VICTIM), 18);
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(address(attacker)), 18);
        assertGt(victimBefore, 59 ether, "victim had funds to steal");
        assertEq(USDC.balanceOf(VICTIM), victimBefore, "victim keeps all USDC");
        assertEq(USDC.allowance(VICTIM, address(FIBER)), allowanceBefore, "approval untouched");
        assertEq(USDC.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertFalse(FIBER.isAllowListed(address(USDC), abi.encodeWithSignature("transferFrom(address,address,uint256)")));
    }

    /// The patch keeps the router working: once the owner allow-lists a real swap
    /// (PancakeRouter.swapExactTokensForTokens), a user's swap-and-cross goes through and
    /// the foundry token reaches the pool.
    function test_patched_allowListedSwapAndCrossStillWorks() public {
        _applyPatch();
        vm.store(address(FIBER), bytes32(uint256(1)), bytes32(uint256(uint160(REAL_OWNER))));
        assertEq(FIBER.owner(), REAL_OWNER);

        bytes4[] memory selectors = new bytes4[](1);
        selectors[0] = IPancakeRouterLike.swapExactTokensForTokens.selector;
        vm.prank(REAL_OWNER);
        FIBER.addRouterAndSelectors(PANCAKE_ROUTER, selectors);

        // Only the owner can extend the allow-list.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        FIBER.addRouterAndSelectors(address(USDC), selectors);

        address alice = makeAddr("alice");
        uint256 amountIn = 0.01 ether;
        uint256 amountCrossMin = 1 ether; // 1 USDC; 0.01 WBNB buys ~2.27 USDC at this block
        deal(address(WBNB), alice, amountIn);

        address[] memory path = new address[](2);
        path[0] = address(WBNB);
        path[1] = address(USDC);
        bytes memory swapData = abi.encodeWithSelector(
            IPancakeRouterLike.swapExactTokensForTokens.selector,
            amountIn, amountCrossMin, path, address(FIBER), block.timestamp + 60
        );

        uint256 poolBefore = USDC.balanceOf(POOL);
        uint256 routerBefore = USDC.balanceOf(address(FIBER));
        vm.startPrank(alice);
        WBNB.approve(address(FIBER), amountIn);
        FIBER.swapAndCrossOneInch(
            PANCAKE_ROUTER, amountIn, amountCrossMin, 43_114, CROSS_TOKEN, alice, 0, swapData,
            address(WBNB), address(USDC)
        );
        vm.stopPrank();

        uint256 swapSurplus = USDC.balanceOf(address(FIBER)) - routerBefore;
        emit log_named_decimal_uint("patched: USDC bridged to pool", USDC.balanceOf(POOL) - poolBefore, 18);
        emit log_named_decimal_uint("patched: swap output above amountCrossMin left in router", swapSurplus, 18);
        assertEq(WBNB.balanceOf(alice), 0, "alice's WBNB was swapped");
        assertEq(USDC.balanceOf(POOL) - poolBefore, amountCrossMin, "pool received amountCrossMin USDC");
    }
}
