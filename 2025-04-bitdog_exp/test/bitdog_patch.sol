// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./2025-04-bitdog.sol";

// Patch verification for BITDOG (BSC, April 2025): public changeRouterVersion() router hijack.
//
// The fix (patch/fix.diff): changeRouterVersion() gets the `onlyOwner` modifier that the
// original header only carried as a comment (`/*  onlyOwner */`). The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/BITDOG.sol) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// The attack is the Playground's exploit (test/2025-04-bitdog.sol, `BitdogRouterHijack`), a
// standalone copy of the DeFiHackLabs testExploit() body in test/bitdog_exp.sol.
//
// Run offline: _shared/run_poc.sh 2025-04-bitdog_exp -vv

interface IBITDOGView {
    function owner() external view returns (address);
    function transferOwnership(address newOwner) external;
    function changeRouterVersion(uint256 efgnffw, address newRouterAddress) external returns (address newPairAddress);
    function transfer(address recipient, uint256 amount) external returns (bool);
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function uniswapPair() external view returns (address);
    function uniswapV2Router() external view returns (address);
    function isMarketPair(address account) external view returns (bool);
}

/// A well-behaved stand-in for a DEX router the owner might configure: it buys the tokens
/// BITDOG sells for a fixed BNB amount and accepts the liquidity leg.
contract HonestMockRouter {
    IBITDOGView internal immutable token;
    address public immutable pair;
    uint256 public immutable bnbPerSwap;
    uint256 public liquidityBNB;

    constructor(address _token, address _pair, uint256 _bnbPerSwap) payable {
        token = IBITDOGView(_token);
        pair = _pair;
        bnbPerSwap = _bnbPerSwap;
    }

    receive() external payable {}

    function factory() external view returns (address) {
        return address(this);
    }

    function WETH() external pure returns (address) {
        return address(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    }

    function getPair(address, address) external view returns (address) {
        return pair;
    }

    function createPair(address, address) external view returns (address) {
        return pair;
    }

    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256,
        address[] calldata,
        address to,
        uint256
    ) external {
        token.transferFrom(msg.sender, address(this), amountIn);
        (bool ok,) = to.call{value: bnbPerSwap}("");
        require(ok, "pay failed");
    }

    function addLiquidityETH(address, uint256 amountTokenDesired, uint256, uint256, address, uint256)
        external
        payable
        returns (uint256, uint256, uint256)
    {
        token.transferFrom(msg.sender, address(this), amountTokenDesired);
        liquidityBNB += msg.value;
        return (amountTokenDesired, msg.value, 0);
    }
}

contract BitdogPatchTest is Test {
    IBITDOGView constant TOKEN = IBITDOGView(0x4BBb53252B0ceE84e6824e85989Ea2EddEec25F1);
    address constant ROUTER_BEFORE = 0xE0dce975e949Fd437BC5e1072734020dE780C0f9;
    uint256 constant VICTIM_BNB = 2_101_368_297_037_048_768;
    // The fork state already has code at this test contract's first CREATE address (the fake
    // router recorded from the original run), so the test deploys with CREATE2.
    bytes32 constant SALT = keccak256("bitdog-patch");
    string constant PATCHED_RUNTIME = "patch/runtime/0x4bbb53252b0cee84e6824e85989ea2eddeec25f1.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 48_728_493);
        vm.label(address(TOKEN), "BITDOG");
        vm.label(ROUTER_BEFORE, "Original BITDOG Router/Pair");
    }

    function _applyPatch() internal {
        vm.etch(address(TOKEN), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched token is drained by the same exploit contract.
    function test_vulnerable_routerHijackDrainsBNB() public {
        assertEq(address(TOKEN).balance, VICTIM_BNB);
        BitdogRouterHijack exploit = new BitdogRouterHijack{salt: SALT}();
        exploit.attack();
        emit log_named_decimal_uint("vulnerable: exploit BNB", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: BITDOG BNB after", address(TOKEN).balance, 18);
        assertEq(address(TOKEN).balance, 0, "BITDOG drained");
        assertEq(address(exploit).balance, VICTIM_BNB, "attacker took every wei");
        assertTrue(TOKEN.uniswapV2Router() != ROUTER_BEFORE, "router replaced");
    }

    /// The patched token: the same attack reverts at changeRouterVersion() and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 tokenBalBefore = TOKEN.balanceOf(address(TOKEN));
        BitdogRouterHijack exploit = new BitdogRouterHijack{salt: SALT}();

        vm.expectRevert("Ownable: caller is not the owner");
        exploit.attack();

        emit log_named_decimal_uint("patched: exploit BNB", address(exploit).balance, 18);
        emit log_named_decimal_uint("patched: BITDOG BNB after", address(TOKEN).balance, 18);
        assertEq(address(exploit).balance, 0, "attacker gains nothing");
        assertEq(address(TOKEN).balance, VICTIM_BNB, "BITDOG keeps its BNB");
        assertEq(TOKEN.balanceOf(address(TOKEN)), tokenBalBefore, "contract token balance unchanged");
        assertEq(TOKEN.uniswapV2Router(), ROUTER_BEFORE, "router unchanged");
        assertEq(TOKEN.uniswapPair(), ROUTER_BEFORE, "pair unchanged");

        // A direct call from any non-owner account is refused as well.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert("Ownable: caller is not the owner");
        TOKEN.changeRouterVersion(0, makeAddr("someRouter"));
    }

    /// The owner can still migrate the router, and swapAndLiquify() runs through the router the
    /// owner chose. (The current owner is flagged in `_addliquidiwafiwvq` on-chain, which sends
    /// its own call into the function's other branch, so ownership is first handed to a fresh
    /// address with the contract's transferOwnership().)
    function test_patched_ownerCanStillChangeRouter() public {
        _applyPatch();
        address newOwner = makeAddr("newOwner");
        vm.prank(TOKEN.owner());
        TOKEN.transferOwnership(newOwner);

        address pair = makeAddr("newPair");
        HonestMockRouter router = new HonestMockRouter{salt: SALT, value: 1 ether}(address(TOKEN), pair, 1 ether);

        vm.prank(newOwner);
        address returnedPair = TOKEN.changeRouterVersion(0, address(router));
        assertEq(returnedPair, pair, "pair from the router's factory");
        assertEq(TOKEN.uniswapV2Router(), address(router), "router migrated by the owner");
        assertEq(TOKEN.uniswapPair(), pair, "pair migrated by the owner");
        assertTrue(TOKEN.isMarketPair(pair), "new pair registered");

        // Any transfer now triggers swapAndLiquify() through the owner's router.
        uint256 contractTokens = TOKEN.balanceOf(address(TOKEN));
        address alice = makeAddr("alice");
        vm.prank(alice);
        TOKEN.transfer(makeAddr("bob"), 0);

        emit log_named_decimal_uint("router: liquidity BNB received", router.liquidityBNB(), 18);
        assertEq(TOKEN.balanceOf(address(TOKEN)), 0, "contract tokens sold and paired");
        assertEq(TOKEN.balanceOf(address(router)), contractTokens, "router received the tokens");
        assertEq(router.liquidityBNB(), VICTIM_BNB + 1 ether, "BNB went to the owner's router");
        assertEq(alice.balance, 0, "the caller gains nothing");
    }
}
